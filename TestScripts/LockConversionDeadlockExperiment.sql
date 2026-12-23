USE [Experiment];
go

DROP TABLE IF EXISTS [dbo].[AccountBalance];
go

CREATE TABLE [dbo].[AccountBalance] (
	AccountID int NOT NULL IDENTITY CONSTRAINT PK_AccountBalance PRIMARY KEY CLUSTERED,
	Balance decimal(12, 2) NOT NULL
);
go

INSERT INTO [dbo].[AccountBalance] (Balance)
SELECT 1000.00
FROM GENERATE_SERIES(1, 50);
go

CREATE OR ALTER PROC [dbo].[p_ConversionDeadlock]
	@RowCount int
AS
	SET NOCOUNT, XACT_ABORT ON;

	-- Repeatable read is like holdlock.
	-- It's needed to hold onto the shared locks
	-- so that they get converted to X locks.
	SET TRANSACTION ISOLATION LEVEL REPEATABLE READ;

	DECLARE @AccountID int = ABS(CHECKSUM(NEWID())) % @RowCount + 1;
	DECLARE @Balance decimal(12, 2);

	BEGIN TRAN;

	-- We hold onto these shared locks.
	SELECT @Balance = Balance
	FROM [dbo].[AccountBalance]
	WHERE AccountID = @AccountID;

	-- Convert those shared locks into X locks.
	UPDATE [dbo].[AccountBalance]
	SET Balance = @Balance - 1.00
	WHERE AccountID = @AccountID;

	COMMIT;
go

DECLARE @CommandText nvarchar(max) = (
	SELECT CONCAT('EXEC [dbo].[p_ConversionDeadlock] ', COUNT(*), ';')
	FROM [dbo].[AccountBalance]
);

EXEC [Async].[p_Execute] @CommandText = @CommandText, @Seconds = 5, @SessionCount = 5;

EXEC [Async].[p_WaitUntilDone];

SELECT TOP 1000 * FROM [Async].[ErrorLog];

SELECT * FROM [Async].[v_Sessions];

/*
	EXEC [Async].[p_GetDeadlocks] 5;
--*/
