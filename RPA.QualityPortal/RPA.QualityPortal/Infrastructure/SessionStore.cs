using System.Collections.Concurrent;
using Microsoft.Extensions.Caching.Distributed;
using Newtonsoft.Json;
using Newtonsoft.Json.Serialization;

namespace RPA.QualityPortal.Infrastructure
{
    // Server-side store for objects that span several requests of one user's browser session
    // (replaces ASP.NET's InProc Session). TD04 (Workflow Session State): entries are persisted in
    // Azure Managed Redis so the session survives restarts and is shared by every instance of the app.
    public interface ISessionStore
    {
        object Get(string key);

        void Set(string key, object value);

        void Clear();
    }

    public class SessionStore : ISessionStore
    {
        // The old web.config used a session timeout of 480 minutes; Redis renews this window (sliding)
        // on every read or write instead of needing a separate purge pass.
        private static readonly TimeSpan Timeout = TimeSpan.FromMinutes(480);
        private const string CookieName = ".QualityPortal.Session";
        private const string CacheKeyPrefix = "qualityportal:session:";

        private const string ItemsKey = ".QualityPortal.SessionState";

        private static readonly JsonSerializerSettings SerializerSettings = new JsonSerializerSettings
        {
            TypeNameHandling = TypeNameHandling.Auto,
            PreserveReferencesHandling = PreserveReferencesHandling.Objects,
            ReferenceLoopHandling = ReferenceLoopHandling.Serialize,
            SerializationBinder = new SessionSerializationBinder(),
            DateTimeZoneHandling = DateTimeZoneHandling.RoundtripKind
        };

        private readonly IHttpContextAccessor httpContextAccessor;
        private readonly IDistributedCache cache;

        public SessionStore(IHttpContextAccessor httpContextAccessor, IDistributedCache cache)
        {
            this.httpContextAccessor = httpContextAccessor;
            this.cache = cache;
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
            }
            else
            {
                state.Values[key] = value;
            }

            Save(state);
        }

        public void Clear()
        {
            var state = State(create: false);

            if (state == null)
            {
                return;
            }

            state.Values.Clear();
            cache.Remove(CacheKey(state.SessionId));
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

            var state = new SessionState(sessionId, Load(sessionId));
            context.Items[ItemsKey] = state;

            // Objects are handed out by reference and callers may mutate them after Get,
            // so the loaded entries are written back when the request finishes.
            context.Response.RegisterForDispose(new FlushOnDispose(() => Save(state)));

            return state;
        }

        private static bool IsValidSessionId(string sessionId)
        {
            return !string.IsNullOrEmpty(sessionId) && sessionId.Length == 32 && sessionId.All(Uri.IsHexDigit);
        }

        private ConcurrentDictionary<string, object> Load(string sessionId)
        {
            var values = new ConcurrentDictionary<string, object>();
            var json = cache.GetString(CacheKey(sessionId));

            if (string.IsNullOrEmpty(json))
            {
                return values;
            }

            try
            {
                var stored = JsonConvert.DeserializeObject<Dictionary<string, object>>(json, SerializerSettings);

                if (stored != null)
                {
                    foreach (var pair in stored)
                    {
                        if (pair.Value != null)
                        {
                            values[pair.Key] = pair.Value;
                        }
                    }
                }
            }
            catch (JsonException)
            {
                // An entry written by an incompatible build is treated as absent
            }

            return values;
        }

        private void Save(SessionState state)
        {
            var cacheKey = CacheKey(state.SessionId);

            if (state.Values.IsEmpty)
            {
                cache.Remove(cacheKey);
                return;
            }

            var json = JsonConvert.SerializeObject(new Dictionary<string, object>(state.Values), SerializerSettings);

            cache.SetString(cacheKey, json, new DistributedCacheEntryOptions { SlidingExpiration = Timeout });
        }

        private static string CacheKey(string sessionId) => CacheKeyPrefix + sessionId;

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

        // Session data comes from the cache, so only application and BCL types may be materialised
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
