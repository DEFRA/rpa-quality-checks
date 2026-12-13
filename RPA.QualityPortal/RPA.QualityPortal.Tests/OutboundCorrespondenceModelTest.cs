using NUnit.Framework;
using RPA.QualityPortal.Models.CheckTypes;
using RPA.QualityPortal.Models.OutboundCorrespondenceDropDowns;

namespace RPA.QualityPortal.Tests
{
    [TestFixture]
    public class OutboundCorrespondenceModelTest
    {
        // A posted create form carries only the prefix ids, so the navigations are null during model validation.
        [Test]
        public void Full_References_Do_Not_Throw_When_Prefix_Navigations_Are_Null()
        {
            var model = new OutboundCorrespondence { UniqueId = "123456", CRMRef = "123456-A1B2C3" };

            Assert.That(model.UniqueIdentifierFull, Is.EqualTo("123456"));
            Assert.That(model.CrmReferenceFull, Is.EqualTo("123456-A1B2C3"));
        }

        [Test]
        public void Full_References_Include_Prefix_When_Loaded()
        {
            var model = new OutboundCorrespondence
            {
                UniqueId = "123456",
                UniqueIdentifierPrefix = new UniqueIdentifierPrefix { Text = "UID" },
                CRMRef = "123456-A1B2C3",
                CRMRefPrefix = new CRMRefPrefix { Text = "CRM-" }
            };

            Assert.That(model.UniqueIdentifierFull, Is.EqualTo("UID123456"));
            Assert.That(model.CrmReferenceFull, Is.EqualTo("CRM-123456-A1B2C3"));
        }
    }
}
