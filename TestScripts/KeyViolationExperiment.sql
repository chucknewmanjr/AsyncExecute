drop table if exists [dbo].[Transaction];
go

create table [dbo].[Transaction] (
	TransactionID int not null identity 
		constraint PK_Transactions primary key clustered
	, TransactionCode int not null
		constraint UX_TransactionCode unique
	, Occurred int not null
);
go

create or alter proc [dbo].[p_PerformTransactions] as
	set nocount, xact_abort on;

	create table #Data (
		TransactionCode int not null primary key clustered,
	);

	INSERT #Data WITH (TABLOCKX) (TransactionCode)
	SELECT DISTINCT TOP (100) CHECKSUM(NEWID()) % 10000 AS TransactionCode
	FROM GENERATE_SERIES(1, 105)
	ORDER BY TransactionCode;

	begin tran;

	update [dbo].[Transaction]
	set Occurred += 1
	from [dbo].[Transaction] targt
	join #Data src on src.TransactionCode = targt.TransactionCode;

	insert [dbo].[Transaction] (TransactionCode, Occurred)
	select src.TransactionCode, 1
	from #Data src
	where not exists (
			select *
			from [dbo].[Transaction] targt
			where targt.TransactionCode = src.TransactionCode
		);

	commit;
go

EXEC [Async].[p_Execute] 
	@CommandText = 'EXEC [dbo].[p_PerformTransactions];'
	, @Seconds = 10
	, @SessionCount = 50;

exec [Async].[p_WaitUntilDone];

select ErrorNumber, ErrorType, ErrorLine, ErrorProcedure, count(*) as ErrorCount
from [Async].[ErrorLog]
group by ErrorNumber, ErrorType, ErrorLine, ErrorProcedure;

select COUNT(*) as TotalInserts, SUM(Occurred - 1) as TotalUpdates -- select *
from [dbo].[Transaction];

/*
	select * from [Async].[v_Sessions] order by SessionNumber;

	EXEC [Async].[p_DeleteJobs];
--*/


