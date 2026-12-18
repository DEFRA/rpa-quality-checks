using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Http;
using Microsoft.Extensions.Caching.Distributed;
using Microsoft.Extensions.Configuration;
using Moq;
using NUnit.Framework;
using RPA.QualityPortal.Infrastructure;
using RPA.QualityPortal.Services;

namespace RPA.QualityPortal.Tests.Infrastructure
{
    // Exercises the Azure Managed Redis-backed SessionStore (TD04: Workflow Session State) against
    // a real Redis server, so the persistence, isolation and type round-tripping it depends on are
    // proven rather than assumed. Set QUALITYPORTAL_TEST_REDIS_CONNECTION to a reachable
    // "host:port" (a plain local/offline Redis, no Entra ID auth) to run these; otherwise they are
    // skipped (there is no Redis available in every environment that runs the suite).
    [TestFixture]
    public class SessionStoreTests
    {
        private const string CookieName = ".QualityPortal.Session";

        private static readonly string ConnectionString =
            Environment.GetEnvironmentVariable("QUALITYPORTAL_TEST_REDIS_CONNECTION");

        private static IDistributedCache cache;

        [SetUp]
        public void SkipIfNoRedisConfigured()
        {
            if (string.IsNullOrEmpty(ConnectionString))
            {
                Assert.Ignore("QUALITYPORTAL_TEST_REDIS_CONNECTION is not set; skipping Redis-backed session tests.");
            }

            cache ??= RedisSessionConfiguration.CreateDistributedCache(new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string> { ["Redis:ConnectionString"] = ConnectionString })
                .Build());
        }

        private static ISessionStore CreateStore(DefaultHttpContext context)
        {
            var accessor = new Mock<IHttpContextAccessor>();
            accessor.Setup(x => x.HttpContext).Returns(context);

            return new SessionStore(accessor.Object, cache);
        }

        private static DefaultHttpContext NewRequestContext(string cookieValue = null)
        {
            var context = new DefaultHttpContext();

            if (cookieValue != null)
            {
                context.Request.Headers.Append("Cookie", $"{CookieName}={cookieValue}");
            }

            return context;
        }

        private static string IssuedSessionCookie(DefaultHttpContext context)
        {
            var setCookie = context.Response.Headers.SetCookie.ToString();
            var match = Regex.Match(setCookie, CookieName.Replace(".", "\\.") + "=([0-9a-f]{32})");
            Assert.That(match.Success, Is.True, "Expected a session cookie to be issued, got: " + setCookie);

            return match.Groups[1].Value;
        }

        public class BankAccountLike
        {
            public int CheckId { get; set; }
            public string SortCode { get; set; }
            public List<string> Notes { get; set; } = new();
        }

        [Test]
        public void Set_Then_Get_Round_Trips_A_Complex_Object_Within_The_Same_Request()
        {
            var context = NewRequestContext();
            var store = CreateStore(context);
            var value = new BankAccountLike { CheckId = 42, SortCode = "12-34-56", Notes = { "a", "b" } };

            store.Set("CreateGeneral", value);
            var result = store.Get("CreateGeneral") as BankAccountLike;

            Assert.That(result, Is.Not.Null, "Value must come back as the original CLR type, not a JObject.");
            Assert.That(result.CheckId, Is.EqualTo(42));
            Assert.That(result.SortCode, Is.EqualTo("12-34-56"));
            CollectionAssert.AreEqual(new[] { "a", "b" }, result.Notes);
        }

        [Test]
        public void Value_Persists_In_Redis_Across_A_New_Store_Instance()
        {
            var firstRequest = NewRequestContext();
            var firstStore = CreateStore(firstRequest);
            firstStore.Set("ChallengeData", "hello-from-session");

            var sessionId = IssuedSessionCookie(firstRequest);

            // A fresh SessionStore over a fresh request simulates a different app instance (or a
            // restart) picking up a replica's in-flight session from the shared cache, instead of
            // losing it the way the old in-process cache did.
            var secondRequest = NewRequestContext(sessionId);
            var secondStore = CreateStore(secondRequest);

            Assert.That(secondStore.Get("ChallengeData"), Is.EqualTo("hello-from-session"));
        }

        [Test]
        public void Different_Sessions_Do_Not_See_Each_Others_Values()
        {
            var storeA = CreateStore(NewRequestContext());
            var storeB = CreateStore(NewRequestContext());

            storeA.Set("MIPage", "MIDetailsIndividual");
            storeB.Set("MIPage", "MIDetailsOverview");

            Assert.That(storeA.Get("MIPage"), Is.EqualTo("MIDetailsIndividual"));
            Assert.That(storeB.Get("MIPage"), Is.EqualTo("MIDetailsOverview"));
        }

        [Test]
        public void Clear_Removes_The_Session_Entry_From_The_Cache()
        {
            var firstRequest = NewRequestContext();
            var firstStore = CreateStore(firstRequest);
            firstStore.Set("PreviousResult", "Pass");

            var sessionId = IssuedSessionCookie(firstRequest);
            firstStore.Clear();

            var secondRequest = NewRequestContext(sessionId);
            var secondStore = CreateStore(secondRequest);

            Assert.That(secondStore.Get("PreviousResult"), Is.Null);
        }

        [Test]
        public void Setting_A_Key_To_Null_Removes_Only_That_Key()
        {
            var firstRequest = NewRequestContext();
            var firstStore = CreateStore(firstRequest);
            firstStore.Set("EditGeneral", "keep-me");
            firstStore.Set("EditQuestions", "remove-me");
            firstStore.Set("EditQuestions", null);

            var sessionId = IssuedSessionCookie(firstRequest);
            var secondStore = CreateStore(NewRequestContext(sessionId));

            Assert.That(secondStore.Get("EditGeneral"), Is.EqualTo("keep-me"));
            Assert.That(secondStore.Get("EditQuestions"), Is.Null);
        }
    }
}
