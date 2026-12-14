using System.Collections.Concurrent;
using Microsoft.Data.SqlClient;
using Newtonsoft.Json;
using Newtonsoft.Json.Serialization;

namespace RPA.QualityPortal.Infrastructure
{
    // Server-side store for objects that span several requests of one user's browser session
    // (replaces ASP.NET's InProc Session). Entries are persisted in Azure SQL Database so the
    // session survives restarts and is shared by every instance of the app.
    public interface ISessionStore
    {
        object Get(string key);

        void Set(string key, object value);

        void Clear();
    }

    public class SessionStore : ISessionStore
    {
        // The old web.config used a session timeout of 480 minutes
        private static readonly TimeSpan Timeout = TimeSpan.FromMinutes(480);
        private const string CookieName = ".QualityPortal.Session";

        private const string ItemsKey = ".QualityPortal.SessionState";

        // Expired rows are purged opportunistically; at most once per interval per instance
        private static readonly TimeSpan PurgeInterval = TimeSpan.FromMinutes(15);
        private static DateTime nextPurgeUtc = DateTime.MinValue;
        private static volatile bool schemaReady;
        private static readonly object SchemaLock = new object();

        private static readonly JsonSerializerSettings SerializerSettings = new JsonSerializerSettings
        {
            TypeNameHandling = TypeNameHandling.Auto,
            PreserveReferencesHandling = PreserveReferencesHandling.Objects,
            ReferenceLoopHandling = ReferenceLoopHandling.Serialize,
            SerializationBinder = new SessionSerializationBinder(),
            DateTimeZoneHandling = DateTimeZoneHandling.RoundtripKind
        };

        private readonly IHttpContextAccessor httpContextAccessor;
        private readonly string connectionString;

        public SessionStore(IHttpContextAccessor httpContextAccessor, IConfiguration configuration)
        {
            this.httpContextAccessor = httpContextAccessor;
            connectionString = configuration.GetConnectionString("QualityContext")
                ?? throw new InvalidOperationException("ConnectionStrings:QualityContext is required for the session store.");
        }

        public object Get(string key)
        {
            var state = State(create: false);

            return state != null && state.Values.TryGetValue(key, out var value) ? value : null;
        }

        public void Set(string key, object value)
        {
            var state = State(create: true);

            if (value == null)
            {
                state.Values.TryRemove(key, out _);
                Delete(state.SessionId, key);
            }
            else
            {
                state.Values[key] = value;
                Upsert(state.SessionId, key, value);
            }
        }

        public void Clear()
        {
            var state = State(create: false);

            if (state == null)
            {
                return;
            }

            state.Values.Clear();
            Delete(state.SessionId, null);
        }

        private SessionState State(bool create)
        {
            var context = httpContextAccessor.HttpContext
                ?? throw new InvalidOperationException("Session data is only available during a request.");

            if (context.Items[ItemsKey] is SessionState current)
            {
                return current;
            }

            // A session created earlier in this request is not in the request cookies yet
            var sessionId = context.Items[CookieName] as string;

            if (string.IsNullOrEmpty(sessionId))
            {
                context.Request.Cookies.TryGetValue(CookieName, out sessionId);
            }

            if (!IsValidSessionId(sessionId))
            {
                if (!create)
                {
                    return null;
                }

                sessionId = Guid.NewGuid().ToString("N");

                context.Response.Cookies.Append(CookieName, sessionId, new CookieOptions
                {
                    HttpOnly = true,
                    Secure = context.Request.IsHttps,
                    IsEssential = true,
                    SameSite = SameSiteMode.Lax
                });

                context.Items[CookieName] = sessionId;
            }

            EnsureSchema();

            var state = new SessionState(sessionId, Load(sessionId));
            context.Items[ItemsKey] = state;

            // Objects are handed out by reference and callers may mutate them after Get,
            // so the loaded entries are written back when the request finishes.
            context.Response.RegisterForDispose(new FlushOnDispose(() => Flush(state)));

            return state;
        }

        private static bool IsValidSessionId(string sessionId)
        {
            return !string.IsNullOrEmpty(sessionId) && sessionId.Length == 32 && sessionId.All(Uri.IsHexDigit);
        }

        private ConcurrentDictionary<string, object> Load(string sessionId)
        {
            var values = new ConcurrentDictionary<string, object>();

            using var connection = new SqlConnection(connectionString);
            connection.Open();

            using (var command = connection.CreateCommand())
            {
                command.CommandText = @"
                    UPDATE dbo.SessionStore SET ExpiresAtUtc = @expires
                    WHERE SessionId = @id AND ExpiresAtUtc > @now;

                    SELECT [Key], [Value] FROM dbo.SessionStore
                    WHERE SessionId = @id AND ExpiresAtUtc > @now;";
                command.Parameters.AddWithValue("@id", sessionId);
                command.Parameters.AddWithValue("@now", DateTime.UtcNow);
                command.Parameters.AddWithValue("@expires", DateTime.UtcNow.Add(Timeout));

                using var reader = command.ExecuteReader();

                while (reader.Read())
                {
                    try
                    {
                        // The declared type must be passed explicitly as object: TypeNameHandling.Auto
                        // only embeds/reads back $type when the declared type differs from the actual
                        // type, and Get/Set are both declared as object.
                        var value = JsonConvert.DeserializeObject(reader.GetString(1), typeof(object), SerializerSettings);

                        if (value != null)
                        {
                            values[reader.GetString(0)] = value;
                        }
                    }
                    catch (JsonException)
                    {
                        // An entry written by an incompatible build is treated as absent
                    }
                }
            }

            PurgeExpired(connection);

            return values;
        }

        private void Flush(SessionState state)
        {
            foreach (var pair in state.Values)
            {
                Upsert(state.SessionId, pair.Key, pair.Value);
            }
        }

        private void Upsert(string sessionId, string key, object value)
        {
            // See the matching comment in Load: the declared type must be object so
            // TypeNameHandling.Auto actually writes $type for non-primitive values.
            var json = JsonConvert.SerializeObject(value, typeof(object), Formatting.None, SerializerSettings);

            using var connection = new SqlConnection(connectionString);
            connection.Open();

            using var command = connection.CreateCommand();
            command.CommandText = @"
                MERGE dbo.SessionStore WITH (HOLDLOCK) AS target
                USING (SELECT @id AS SessionId, @key AS [Key]) AS source
                    ON target.SessionId = source.SessionId AND target.[Key] = source.[Key]
                WHEN MATCHED THEN
                    UPDATE SET [Value] = @value, ExpiresAtUtc = @expires
                WHEN NOT MATCHED THEN
                    INSERT (SessionId, [Key], [Value], ExpiresAtUtc)
                    VALUES (@id, @key, @value, @expires);";
            command.Parameters.AddWithValue("@id", sessionId);
            command.Parameters.AddWithValue("@key", key);
            command.Parameters.AddWithValue("@value", json);
            command.Parameters.AddWithValue("@expires", DateTime.UtcNow.Add(Timeout));
            command.ExecuteNonQuery();
        }

        private void Delete(string sessionId, string key)
        {
            using var connection = new SqlConnection(connectionString);
            connection.Open();

            using var command = connection.CreateCommand();
            command.CommandText = key == null
                ? "DELETE FROM dbo.SessionStore WHERE SessionId = @id"
                : "DELETE FROM dbo.SessionStore WHERE SessionId = @id AND [Key] = @key";
            command.Parameters.AddWithValue("@id", sessionId);

            if (key != null)
            {
                command.Parameters.AddWithValue("@key", key);
            }

            command.ExecuteNonQuery();
        }

        private static void PurgeExpired(SqlConnection connection)
        {
            var now = DateTime.UtcNow;

            if (now < nextPurgeUtc)
            {
                return;
            }

            nextPurgeUtc = now.Add(PurgeInterval);

            using var command = connection.CreateCommand();
            command.CommandText = "DELETE FROM dbo.SessionStore WHERE ExpiresAtUtc <= @now";
            command.Parameters.AddWithValue("@now", now);
            command.ExecuteNonQuery();
        }

        // Creates the table on first use so no separate migration step is needed
        private void EnsureSchema()
        {
            if (schemaReady)
            {
                return;
            }

            lock (SchemaLock)
            {
                if (schemaReady)
                {
                    return;
                }

                using var connection = new SqlConnection(connectionString);
                connection.Open();

                using var command = connection.CreateCommand();
                command.CommandText = @"
                    IF OBJECT_ID(N'dbo.SessionStore', N'U') IS NULL
                    BEGIN
                        CREATE TABLE dbo.SessionStore
                        (
                            SessionId    CHAR(32)       NOT NULL,
                            [Key]        NVARCHAR(200)  NOT NULL,
                            [Value]      NVARCHAR(MAX)  NOT NULL,
                            ExpiresAtUtc DATETIME2(0)   NOT NULL,
                            CONSTRAINT PK_SessionStore PRIMARY KEY CLUSTERED (SessionId, [Key])
                        );
                        CREATE INDEX IX_SessionStore_ExpiresAtUtc ON dbo.SessionStore (ExpiresAtUtc);
                    END";
                command.ExecuteNonQuery();

                schemaReady = true;
            }
        }

        private sealed class SessionState
        {
            public SessionState(string sessionId, ConcurrentDictionary<string, object> values)
            {
                SessionId = sessionId;
                Values = values;
            }

            public string SessionId { get; }

            public ConcurrentDictionary<string, object> Values { get; }
        }

        private sealed class FlushOnDispose : IDisposable
        {
            private readonly Action flush;

            public FlushOnDispose(Action flush)
            {
                this.flush = flush;
            }

            public void Dispose() => flush();
        }

        // Session data comes from a database, so only application and BCL types may be materialised
        private sealed class SessionSerializationBinder : DefaultSerializationBinder
        {
            public override Type BindToType(string assemblyName, string typeName)
            {
                var type = base.BindToType(assemblyName, typeName);
                var assembly = type.Assembly.GetName().Name;

                var allowed = assembly == typeof(SessionStore).Assembly.GetName().Name
                    || assembly == "System.Private.CoreLib"
                    || assembly == "System.Collections"
                    || assembly == "System.Collections.Concurrent"
                    || assembly == "System.Linq"
                    || assembly.StartsWith("X.PagedList", StringComparison.Ordinal);

                if (!allowed)
                {
                    throw new JsonSerializationException($"Type '{typeName}' is not permitted in session data.");
                }

                return type;
            }
        }
    }

    // Store that is not tied to a browser session (single owner, e.g. a unit test or a controller created by hand)
    public class InMemorySessionStore : ISessionStore
    {
        private readonly ConcurrentDictionary<string, object> values = new ConcurrentDictionary<string, object>();

        public object Get(string key) => values.GetValueOrDefault(key);

        public void Set(string key, object value)
        {
            if (value == null) { values.TryRemove(key, out _); } else { values[key] = value; }
        }

        public void Clear() => values.Clear();
    }

    // Dictionary-style view of the session store, so controllers keep using Session["key"] = value.
    public class SessionBag
    {
        private readonly ISessionStore store;

        public SessionBag(ISessionStore store)
        {
            this.store = store;
        }

        public object this[string key]
        {
            get => store.Get(key);
            set => store.Set(key, value);
        }

        public void Clear()
        {
            store.Clear();
        }
    }
}
