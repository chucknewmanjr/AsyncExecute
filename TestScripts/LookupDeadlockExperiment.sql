use Experiment;
go

drop table if exists [dbo].[Inventory];
go

create table [dbo].[Inventory] (
	InventoryID  int not null identity constraint PK_Inventory primary key clustered,
	SKU varchar(20) not null, -- In UQ_SKU
	Quantity int not null, -- In UQ_SKU
	Price decimal(9,2) not null
);
go

-- Include quantity so that when it changes, both the clustered and this index get changed.
create unique index UQ_SKU on [dbo].[Inventory] (SKU) include (Quantity);
go

-- Insert test data.
insert [dbo].[Inventory] (SKU, Price, Quantity)
select SUBSTRING(cast(newid() as varchar(50)), 17, 13) as SKU
	, abs(checksum(newid())) % 100000 / 100e0 as Price
	, 100 as Quantity
from GENERATE_SERIES(1, 100);
go

create or alter proc [dbo].[p_PerformTransactions] @RowCount int as
	/*
		EXEC [dbo].[p_PerformTransactions] 100;
	*/
	set nocount, xact_abort on;

	-- Pick a row.
	declare @SKU varchar(20) = (
		select SKU 
		from [dbo].[Inventory] 
		where InventoryID = abs(CHECKSUM(newid())) % @RowCount + 1
	);
	declare @InventoryID int;
	declare @Quantity int;
	declare @Price int;

	begin tran;

	-- It takes a lookup step in the execution plan to get the Price.
	SELECT @InventoryID = InventoryID
		, @Quantity = Quantity
		, @Price = Price
	FROM [dbo].[Inventory]
	where SKU = @SKU;

	if @Quantity < 50
		set @Quantity = @Quantity + 100; -- Restock.
	else
		set @Quantity = @Quantity - 1; -- Decrement.

	-- Quantity is in both indexes.
	update [dbo].[Inventory]
	set Quantity = @Quantity
	where InventoryID = @InventoryID;

	commit;
go

declare @CommandText nvarchar(max) = (
	select concat('EXEC [dbo].[p_PerformTransactions] ', count(*), ';')
	from [dbo].[Inventory]
);

print @CommandText;

EXEC [Async].[p_Execute] @CommandText = @CommandText, @Seconds = 5, @SessionCount = 5;

exec [Async].[p_WaitUntilDone];

select top 10000 * from [Async].[ErrorLog];

--/*
	EXEC [Async].[p_GetDeadlocks] 20;

	select top 10000 * from [Async].[v_Sessions]
--*/


