USE [RPA.QualityPortal];
GO
SET NOCOUNT ON;
SET XACT_ABORT ON;

BEGIN TRY
BEGIN TRAN;

-- Synthetic, repeatable seed. Run against an empty test database only.
IF EXISTS (SELECT 1 FROM dbo.[Check]) THROW 50001, 'Seed requires an empty Check table.', 1;
IF EXISTS (SELECT 1 FROM dbo.CheckType) THROW 50002, 'Seed requires an empty CheckType table.', 1;

-- The application hard-codes these ids: 1 Outbound, 2 Outbound ReCheck, 3 Bank Account, 4 Bank ReCheck.
SET IDENTITY_INSERT dbo.CheckType ON;
INSERT dbo.CheckType (CheckTypeId,[Name],[Order]) VALUES
    (1,N'Outbound Correspondence',1),
    (2,N'Outbound Correspondence ReCheck',2),
    (3,N'Bank Account',3),
    (4,N'Bank Account ReCheck',4);
SET IDENTITY_INSERT dbo.CheckType OFF;

DECLARE @OutboundType int=1, @OutboundReType int=2, @BankType int=3, @BankReType int=4;
INSERT dbo.AmendmentReason ([Text],Active) VALUES
    (N'Incorrect information',1),(N'Missing evidence',1),(N'Clarification required',1);

INSERT dbo.BACheckType ([Text],Active) VALUES (N'New bank account',1),(N'Bank account amendment',1);

INSERT dbo.BusinessArea ([Text],Active) VALUES (N'Customer Services',1),(N'Operations',1);

INSERT dbo.ChallengeOutcome ([Text],Active) VALUES (N'Upheld',1),(N'Rejected',1),(N'Pending',1);

INSERT dbo.CorrespondenceType ([Text],Active) VALUES (N'Letter',1),(N'Email',1);

INSERT dbo.CRMRefPrefix ([Text],Active) VALUES (N'CRM',1),(N'CASE',1);

INSERT dbo.Scheme ([Text],Active) VALUES (N'Synthetic Scheme A',1),(N'Synthetic Scheme B',1);

INSERT dbo.UniqueIdentifierPrefix ([Text],Active) VALUES (N'UID',1),(N'REF',1);

INSERT dbo.Result ([Text]) VALUES (N'Approved'),(N'Approved Advisory'),(N'Not Approved');

INSERT dbo.FailReason ([Text],Active,CheckTypeId) VALUES
    (N'Incorrect account details',1,@BankType),
    (N'Insufficient verification',1,@BankType),
    (N'Incorrect template',1,@OutboundType),
    (N'Missing mandatory information',1,@OutboundType);

-- Bank Account views render 11 questions (indices 0-10), grouped 3/1/4/3.
INSERT dbo.Question ([Text]) VALUES
    (N'Is the information accurate?'),(N'Is supporting evidence available?'),
    (N'Was the correct process followed?'),(N'Is the record complete?'),
    (N'Has the customer identity been verified?'),(N'Have the bank details been validated?'),
    (N'Do the account name and number match?'),(N'Is the sort code valid?'),
    (N'Is the change request documented?'),(N'Has the customer been notified?'),
    (N'Has the case been closed correctly?');

-- Recheck types need their own question sets (looked up by CheckType name).
INSERT dbo.CheckQuestion (CheckTypeId,QuestionId,[Order])
SELECT t.CheckTypeId,q.QuestionId,q.QuestionId
FROM dbo.CheckType t CROSS JOIN dbo.Question q;

SET IDENTITY_INSERT dbo.Control ON;
INSERT dbo.Control (ControlId,Property,Active) VALUES (1,N'Synthetic quality control',1);
SET IDENTITY_INSERT dbo.Control OFF;

DECLARE @i int=1, @id int, @recheckId int, @kind int, @dt datetime, @fail int, @result int, @n int, @rc int;

        -- The application matches these Result texts literally ("Approved" / "Not Approved" / "Approved Advisory").
        DECLARE @pass int=(SELECT ResultId FROM dbo.Result WHERE [Text]=N'Approved'),
        @failed int=(SELECT ResultId FROM dbo.Result WHERE [Text]=N'Not Approved');

WHILE @i<=100
BEGIN
    SET @kind=CASE WHEN @i%2=0 THEN @OutboundType ELSE @BankType END;
    SET @dt=DATEADD(day,-(@i*2),CAST('2026-12-01' AS datetime));
    SET @fail=CASE WHEN @i%5=0 THEN 1 ELSE 0 END;

    INSERT dbo.[Check]
        (PersonName,QCCompletedByName,DateQCCompleted,Archived,CheckTypeId,EmailNotifications)
    VALUES
        (CONCAT(N'Synthetic User ',RIGHT(CONCAT('000',@i),3)),
         CASE WHEN @i%7=0 THEN NULL ELSE N'Synthetic Reviewer' END,
         CASE WHEN @i%7=0 THEN NULL ELSE DATEADD(day,1,@dt) END,
         CASE WHEN @i%11=0 THEN 1 ELSE 0 END,@kind,1);

    SET @id=SCOPE_IDENTITY();

    SET @result=CASE WHEN @fail=1 THEN @failed ELSE @pass END;

    -- Outstanding (uncompleted) checks have no result and no answers yet.
    IF @i%7<>0
    BEGIN
        INSERT dbo.CheckResult (CheckId,ResultId,Active) VALUES (@id,@result,1);

        INSERT dbo.Answer ([Text],QuestionId,CheckId)
        SELECT CASE WHEN @fail=1 AND QuestionId=1 THEN N'No' ELSE N'Yes' END,QuestionId,@id
        FROM dbo.Question;
    END

    INSERT dbo.Audit (DateQCUpdated,CheckId,Comments,AmendmentReason_AmendmentReasonId)
    VALUES (DATEADD(hour,2,@dt),@id,N'Synthetic audit entry',
            CASE WHEN @fail=1 THEN (SELECT MIN(AmendmentReasonId) FROM dbo.AmendmentReason) ELSE NULL END);

    IF @kind=@BankType
    BEGIN
        INSERT dbo.BankAccount
            (CheckId,SBI,FRN,BACheckTypeId,BusinessName,ManagerName,DateQcCreated,Comments,
             FailReasonId,ReCheckRequired,CoachingPoint,InitialReCheckDecision,Overriden)
        VALUES
            (@id,CAST(200000000+@i AS nvarchar(9)),100000000+@i,
             (SELECT MIN(BACheckTypeId) FROM dbo.BACheckType),
             CONCAT(N'Synthetic Farm ',@i),N'Synthetic Manager',@dt,N'Test bank account',
             CASE WHEN @fail=1 THEN (SELECT MIN(FailReasonID) FROM dbo.FailReason WHERE CheckTypeId=@BankType) ELSE NULL END,
             @fail,@fail,@fail,0);

        IF @fail=1
        BEGIN
            -- A recheck is its own Check row (table-per-type), linked to the parent via BankAccountId.
            -- Every 3rd failing bank check gets a two-step recheck chain (first recheck fails, second passes).
            SET @n=1; SET @rc=CASE WHEN @i%30=15 THEN 2 ELSE 1 END;
            WHILE @n<=@rc
            BEGIN
                INSERT dbo.[Check]
                    (PersonName,QCCompletedByName,DateQCCompleted,Archived,CheckTypeId,EmailNotifications)
                VALUES
                    (CONCAT(N'Synthetic Recheck ',RIGHT(CONCAT('000',@i),3)),
                     N'Synthetic Reviewer',DATEADD(day,2*@n,@dt),0,@BankReType,1);

                SET @recheckId=SCOPE_IDENTITY();

                INSERT dbo.CheckResult (CheckId,ResultId,Active)
                VALUES (@recheckId,CASE WHEN @n<@rc THEN @failed ELSE @pass END,1);
                INSERT dbo.Answer ([Text],QuestionId,CheckId)
                SELECT CASE WHEN @n<@rc AND QuestionId=1 THEN N'No' ELSE N'Yes' END,QuestionId,@recheckId FROM dbo.Question;

                INSERT dbo.BankAccountReCheck
                    (CheckId,BankAccountId,ReCheckActive,ReCheckComments,ReCheckCompletedBy,
                     FurtherReCheckRequired,ReCheckCoachingPoint,FailReasonId)
                VALUES
                    (@recheckId,@id,CASE WHEN @n=@rc THEN 1 ELSE 0 END,N'Synthetic recheck',N'Synthetic Reviewer',
                     CASE WHEN @n<@rc THEN 1 ELSE 0 END,0,
                     (SELECT MIN(FailReasonID) FROM dbo.FailReason WHERE CheckTypeId=@BankType));

                SET @n+=1;
            END
        END
    END
    ELSE
    BEGIN
        INSERT dbo.OutboundCorrespondence
            (CheckId,BusinessAreaId,CorrespondenceTypeId,CRMRefPrefixId,FailReasonId,SchemeId,
             UniqueIdentifierPrefixId,TemplateReference,UniqueId,SBI,CRMRef,OutboundCorrespondenceDateSent,
             ManagerName,HEO,SEO,Comments,ReCheckRequired,ExcludeQCResult,InitialReCheckDecision)
        VALUES
            (@id,(SELECT MIN(BusinessAreaId) FROM dbo.BusinessArea),
             (SELECT MIN(CorrespondenceTypeId) FROM dbo.CorrespondenceType),
             (SELECT MIN(CRMRefPrefixId) FROM dbo.CRMRefPrefix),
             CASE WHEN @fail=1 THEN (SELECT MIN(FailReasonID) FROM dbo.FailReason WHERE CheckTypeId=@OutboundType) ELSE NULL END,
             (SELECT MIN(SchemeId) FROM dbo.Scheme),
             (SELECT MIN(UniqueIdentifierPrefixId) FROM dbo.UniqueIdentifierPrefix),
             N'TPL-SYN-001',CONCAT(N'SYN-',@i),CONCAT(N'SBI',RIGHT(CONCAT('000000000',@i),9)),
             CONCAT(N'CRM-SYN-',@i),@dt,N'Synthetic Manager',N'Synthetic HEO',N'Synthetic SEO',
             N'Test correspondence',@fail,0,@fail);

        IF @fail=1
        BEGIN
            INSERT dbo.[Check]
                (PersonName,QCCompletedByName,DateQCCompleted,Archived,CheckTypeId,EmailNotifications)
            VALUES
                (CONCAT(N'Synthetic Recheck ',RIGHT(CONCAT('000',@i),3)),
                 N'Synthetic Reviewer',DATEADD(day,2,@dt),0,@OutboundReType,1);

            SET @recheckId=SCOPE_IDENTITY();

            INSERT dbo.CheckResult (CheckId,ResultId,Active) VALUES (@recheckId,@pass,1);
            INSERT dbo.Answer ([Text],QuestionId,CheckId) SELECT N'Yes',QuestionId,@recheckId FROM dbo.Question;

            INSERT dbo.OutboundCorrespondenceReCheck
                (CheckId,ReCheckActive,ReCheckComments,FurtherReCheckRequired,
                 OutboundCorrespondenceId,ReCheckCompletedBy)
            VALUES
                (@recheckId,1,N'Synthetic recheck',0,@id,N'Synthetic Reviewer');
        END
    END;

    IF @i%10=0 INSERT dbo.Challenge (CheckId,ChallengeDate,ChallengeOutcomeId)
        VALUES (@id,DATEADD(day,3,@dt),(SELECT MIN(ChallengeOutcomeId) FROM dbo.ChallengeOutcome));

    IF @i%5=0 INSERT dbo.CheckAmendmentReason (CheckId,AmendmentReasonId,AmendmentReasonComments)
        VALUES (@id,(SELECT MIN(AmendmentReasonId) FROM dbo.AmendmentReason),N'Synthetic amendment');

    IF @i%9=0 INSERT dbo.LockCheck (CheckId,[Timestamp],CheckLockedBy)
        VALUES (@id,@dt,N'Synthetic Reviewer');

    SET @i+=1;
END;

INSERT dbo.WorkerServiceLog (LastChange,Changes) VALUES ('2026-12-01',100);

COMMIT;

SELECT 'Check' AS TableName,COUNT(*) AS RowsInserted FROM dbo.[Check]
UNION ALL SELECT 'BankAccount',COUNT(*) FROM dbo.BankAccount
UNION ALL SELECT 'BankAccountReCheck',COUNT(*) FROM dbo.BankAccountReCheck
UNION ALL SELECT 'OutboundCorrespondence',COUNT(*) FROM dbo.OutboundCorrespondence
UNION ALL SELECT 'OutboundCorrespondenceReCheck',COUNT(*) FROM dbo.OutboundCorrespondenceReCheck
UNION ALL SELECT 'Answer',COUNT(*) FROM dbo.Answer;
END TRY
BEGIN CATCH
    IF @@TRANCOUNT>0 ROLLBACK;
    THROW;
END CATCH;
GO
