using Azure.Identity;
using Microsoft.Extensions.Caching.Distributed;
using Microsoft.Extensions.Caching.StackExchangeRedis;
using RPA.QualityPortal.Infrastructure;
using StackExchange.Redis;

namespace RPA.QualityPortal.Services;

// TD04 (Workflow Session State): backs the workflow session store with Azure Managed Redis so it
// survives app restarts and is shared across replicas, replacing the per-replica ASP.NET Session
// the legacy application used. This is the agreed HLD design for Quality Portal caching/session state.
public sealed class RedisSessionOptions
{
    public string HostName { get; set; }
    public int Port { get; set; } = 10000;
    public string ManagedIdentityClientId { get; set; }

    // Local/offline development and automated tests only, e.g. "localhost:6379". Never set this in
    // a deployed environment: production authenticates with the managed identity above, not a
    // connection string or access key.
    public string ConnectionString { get; set; }
}

public static class RedisSessionConfiguration
{
    public static IServiceCollection AddQualityPortalRedisSession(this IServiceCollection services, IConfiguration configuration)
    {
        // Validated eagerly, outside the lazy options delegate below, so a misconfigured
        // deployment fails at start-up instead of running unprotected.
        var settings = Settings(configuration);

        services.AddStackExchangeRedisCache(options =>
        {
            options.ConfigurationOptions = BuildConfigurationOptions(settings);
        });
        services.AddScoped<ISessionStore, SessionStore>();

        return services;
    }

    // Exposed so the session store can be exercised directly in tests without duplicating the
    // Entra ID/connection-string selection logic above.
    public static IDistributedCache CreateDistributedCache(IConfiguration configuration) =>
        new RedisCache(Microsoft.Extensions.Options.Options.Create(new RedisCacheOptions
        {
            ConfigurationOptions = BuildConfigurationOptions(Settings(configuration))
        }));

    private static RedisSessionOptions Settings(IConfiguration configuration)
    {
        var section = configuration.GetSection("Redis");
        var settings = section.Get<RedisSessionOptions>(options => options.ErrorOnUnknownConfiguration = true) ?? new();

        if (string.IsNullOrWhiteSpace(settings.ConnectionString))
        {
            if (string.IsNullOrWhiteSpace(settings.HostName))
                throw new InvalidOperationException("Redis:HostName must identify the Azure Managed Redis endpoint.");
            if (!Guid.TryParse(settings.ManagedIdentityClientId, out var clientId) || clientId == Guid.Empty)
                throw new InvalidOperationException("Redis:ManagedIdentityClientId must identify the user-assigned managed identity.");
        }

        return settings;
    }

    private static ConfigurationOptions BuildConfigurationOptions(RedisSessionOptions settings)
    {
        if (!string.IsNullOrWhiteSpace(settings.ConnectionString))
        {
            // Local/offline development and tests only: a plain Redis instance, no Entra ID auth.
            return ConfigurationOptions.Parse(settings.ConnectionString);
        }

        var options = new ConfigurationOptions
        {
            EndPoints = { { settings.HostName, settings.Port } },
            Ssl = true,
            AbortOnConnectFail = false
        };

        // Use only the selected ACA identity, never a developer credential or a stored access key.
        var credential = new ManagedIdentityCredential(ManagedIdentityId.FromUserAssignedClientId(settings.ManagedIdentityClientId));
        options.ConfigureForAzureWithTokenCredentialAsync(credential).GetAwaiter().GetResult();

        return options;
    }
}
