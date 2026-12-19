use [Experiment];
go

drop table if exists [dbo].[Balance];
go

create table [dbo].[Balance] (
	AccountID int not null identity primary key clustered,
	Amount decimal(19,2) not null,
);
go

set nocount on;
go

-- 1 billion lasts 30 withdrawals.
insert into [dbo].[Balance] (Amount) values (1000000000); 
go 10 -- <== Do the insert this many times. That's the number of accounts.

create or alter proc [dbo].[p_Withdraw] as
	set nocount, xact_abort on;

	-- Outside transaction. So locks not held 
	-- for repeatable read or seializable.
	declare @AccountID int = (
		select ABS(CHECKSUM(newid())) % MAX(AccountID) + 1
		from [dbo].[Balance]
	);

	begin tran;

	-- Do this calculation in a separate statement
	-- so that accounts become overdrawn if locks aren't held.
	-- If 2 sessions claim 60% at the same time, 
	-- the account becomes overdrawn.
	declare @Withdrawal decimal(19,2) = (
		select Amount * 0.6
		from [dbo].[Balance]
		where AccountID = @AccountID
	);

	if @Withdrawal > 0 begin;
		update [dbo].[Balance]
		set Amount -= @Withdrawal
		where AccountID = @AccountID
			and @Withdrawal > 0;

		-- See if some other withdrawal snuck inbetween the select and update.
		if (
			select Amount
			from [dbo].[Balance]
			where AccountID = @AccountID
		) < 0
		begin;
			throw 50000, 'Account overdrawn.', 1;
		end;
	end;

	commit;
go

EXEC [Async].[p_Execute] 'EXEC [dbo].[p_Withdraw];', 1, 5;

EXEC [Async].[p_WaitUntilDone];

select distinct SessionNumber, SessionID, ExecutionCount, ErrorNumber, ErrorLine, ErrorProcedure, ErrorMessage 
from [Async].[ErrorLog];

--select * from [Async].[v_Sessions] order by SessionNumber;


