using Microsoft.Extensions.Caching.Distributed;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using StackExchange.Redis;

namespace RPA.QualityPortal.Services;

// Pings the Azure Managed Redis-backed session cache (TD04) with a short-lived round-trip key so
// readiness reflects the actual cache, not just that the client was constructed.
internal sealed class RedisReadinessHealthCheck(IDistributedCache cache, ILogger<RedisReadinessHealthCheck> logger) : IHealthCheck
{
    private const string PingKey = "qualityportal:healthcheck:ping";

    public async Task<HealthCheckResult> CheckHealthAsync(HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var value = Guid.NewGuid().ToString("N");
            var options = new DistributedCacheEntryOptions { AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(30) };

            await cache.SetStringAsync(PingKey, value, options, cancellationToken);

            return await cache.GetStringAsync(PingKey, cancellationToken) == value
                ? HealthCheckResult.Healthy() : HealthCheckResult.Unhealthy();
        }
        catch (Exception exception) when (exception is RedisException or RedisConnectionException or RedisTimeoutException or OperationCanceledException)
        {
            // Redis exceptions can contain endpoint and identity information.
            logger.LogWarning(new EventId(1003, "RedisReadinessFailed"), "Redis readiness check failed.");

            return HealthCheckResult.Unhealthy();
        }
    }
}
