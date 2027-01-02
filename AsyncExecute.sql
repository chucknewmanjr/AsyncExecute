/* -- =========================================================================
	============================== ASYNC EXECUTE ==============================
	              SQL native high-concurrency stress-test harness

	This script creates tables and procs and such for spowning many sessions 
	that all run the same instruction. That instruction is likely a proc.
	It for testing code in a high concurrncy load situation.
	For more info, see
		https://github.com/chucknewmanjr/AsyncExecute

	EXAMPLE

	This example creates a table and then runs 5 jobs for 1 second. 
	They each write to that table. After that, it shows errors, 
	info on each session and the results.

		drop table if exists [dbo].[dm_exec_requests];

		select cast(0 as smallint) as SessionNumber, * 
		into [dbo].[dm_exec_requests]
		from sys.dm_exec_requests where session_id = @@SPID;

		EXEC [Async].[p_Execute] 'insert [dbo].[dm_exec_requests] 
			select [SessionNumber], *
			from sys.dm_exec_requests where session_id = @@SPID;', 1, 5;

		EXEC [Async].[p_WaitUntilDone];

		SELECT * FROM [Async].[ErrorLog]

		SELECT * FROM [Async].[v_Sessions];

		SELECT * FROM [dbo].[dm_exec_requests];

*/ -- =========================================================================

-- This schema is just for the the stuff in this deployment script.
IF SCHEMA_ID('Async') IS NULL EXEC ('CREATE SCHEMA [Async] AUTHORIZATION [dbo]');
GO

-- ============================================================================
-- ERROR LOG TABLE
-- ============================================================================
drop table if exists [Async].[ErrorLog];
go

-- Written into by the catch block in [Async].[p_ExecuteJobStep].
create table [Async].[ErrorLog] (
	ErrorLogID              int not null identity,
	SessionNumber      smallint not null, -- Sequential number used in the name of the job and passed along.
	SessionID          smallint not null, -- @@SPID for a job.
	RunID              smallint not null,
	ExecutionCount          int not null, -- Loop number in [Async].[p_ExecuteJobStep].
	ErrorNumber             int not null, -- ERROR_NUMBER() from catch block.
	ErrorType       varchar(50)     null, -- Short version of message.
	ErrorLine               int not null, -- ERROR_LINE() from catch block.
	ErrorProcedure varchar(500)     null, -- ERROR_PROCEDURE() from catch block.
	OccurTime      datetime2(2) not null, 
	ErrorMessage  varchar(4000) not null, -- ERROR_MESSAGE() from catch block.
	-- Putting SessionNumber first might avoid latch contention.
	constraint PK_ErrorLog primary key clustered (SessionNumber, ErrorLogID)
);
go

-- ============================================================================
-- APP SETTING TABLE
-- ============================================================================
DROP TABLE IF EXISTS [Async].[AppSetting];
GO

CREATE TABLE [Async].[AppSetting] (
	AppSettingName VARCHAR(50) NOT NULL constraint PK_ PRIMARY KEY, 
	AppSettingValue    int     not null
);
GO

create or alter function [Async].[p_GetAppSetting] (
	@AppSettingName sysname
) 
returns int begin;
	-- Get those settings
	return (
		select AppSettingValue 
		from [Async].[AppSetting] with (nolock) 
		where AppSettingName = @AppSettingName
	);
end;
go

-- ============================================================================
-- RUN TABLE
-- ============================================================================
-- drop table if exists [Async].[Run];
if object_id('[Async].[Run]') is null
	create table [Async].[Run] (
		RunID smallint identity constraint PK_Run primary key clustered,
		[Seconds] smallint not null,
		SessionCount smallint not null,
		StartTime datetime2(2) not null,
		CommandText nvarchar(max) not null
	);
go

-- ============================================================================
-- CORE PROCS AND SUCH
-- ============================================================================
CREATE OR ALTER PROC [Async].[p_DeleteJobs] as
	/*
		This proc deletes all the jobs 
		with names that begin with "Async Temporary Job - ".
		It's called by [Async].[p_Execute].
		But it can also be used after calling [Async].[p_Execute].
		It does not check if those jobs are running.
		That's what [Async].[p_CountJobsRunning] is for.

		declare @JobsRunningCount smallint;
		EXEC @JobsRunningCount = [Async].[p_CountJobsRunning];
		if @JobsRunningCount = 0 EXEC [Async].[p_DeleteJobs];
	*/
	SET NOCOUNT, xact_abort ON;

	DECLARE @JobNamePrefix sysname = 'Async Temporary Job - ';

	-- Build the set of delete instructions.
	-- Cast as max so it can handle lots of jobs.
	DECLARE @JobDeleteStatements nvarchar(MAX) = (
		SELECT STRING_AGG(CAST(N'EXEC msdb.dbo.sp_delete_job @job_name = ''' + name + ''';' AS nvarchar(MAX)), N' ')
		FROM msdb.dbo.sysjobs
		WHERE name LIKE @JobNamePrefix + '%'
	);

	-- Execute all the instructions at once.
	EXEC (@JobDeleteStatements);
go

CREATE OR ALTER proc [Async].[p_CountJobsRunning] as
	/*
		This proc returns the number jobs running
		with names that begin with "Async Temporary Job - ".
		It's called by both [Async].[p_Execute] and [Async].[p_WaitUntilDone].
		The key to doing this correctly is the session_id. 
		It has to be the latest from msdb.dbo.syssessions.

		declare @JobsRunningCount int = 1;
		while @JobsRunningCount > 0 begin;
			WAITFOR DELAY '00:00:01.000'; -- Wait a sec.
			EXEC @JobsRunningCount = [Async].[p_CountJobsRunning];
		end;
	*/
	SET NOCOUNT, xact_abort ON;

	DECLARE @JobNamePrefix sysname = 'Async Temporary Job - ';

	RETURN (
		SELECT COUNT(*)
		FROM msdb.dbo.sysjobactivity a
		JOIN msdb.dbo.sysjobs j ON a.job_id = j.job_id
		WHERE j.name LIKE @JobNamePrefix + '%'
			-- Only check the latest session_id.
			AND a.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
			AND a.start_execution_date IS NOT NULL
			AND a.stop_execution_date IS NULL
	);
GO

CREATE OR ALTER PROC [Async].[p_ExecuteJobStep] 
	@CommandText   nvarchar(max),
	@Seconds       smallint,
	@SessionNumber smallint,
	@RunID         smallint
as
	/*
		This proc is executed by the Async Temporary Jobs.
		It repeatedly executes @CommandText for a few seconds.
		@CommandText is executed in a transaction.
		If it fails, the proc writes a row into [Async].[ErrorLog].

		EXEC [Async].[p_ExecuteJobStep] 
			@CommandText = 'EXEC [dbo].[p_DoTheThingy];',
			@Seconds = 5,
			@SessionNumber = 5
			@RunID = 1;
	*/
	SET NOCOUNT, xact_abort ON;

	DECLARE @Command nvarchar(MAX);

	-- The command might have the [SessionNumber] placeholder in it.
	SET @CommandText = REPLACE(@CommandText, '[SessionNumber]', @SessionNumber);

	-- @CommandText can use cast(SESSION_CONTEXT(N'SessionNumber') as int) to retrieve the value.
	EXEC sys.sp_set_session_context 'SessionNumber', @SessionNumber;

	SET @CommandText = REPLACE(@CommandText, '[RunID]', @RunID);

	EXEC sys.sp_set_session_context 'RunID', @RunID;

	DECLARE @ExecutionCount INT = 0;
	DECLARE @Start datetime2(4) = SYSDATETIME();
	declare @Finish datetime2(4) = dateadd(second, @Seconds, @Start)

	WHILE SYSDATETIME() < @Finish BEGIN;
		BEGIN TRY;
			SET @ExecutionCount += 1;

			SET @Command = REPLACE(@CommandText, '[ExecutionCount]', @ExecutionCount);

			EXEC sys.sp_set_session_context 'ExecutionCount', @ExecutionCount;

			-- ================================================================
			EXEC (@Command);
			-- ================================================================

		END TRY
		BEGIN CATCH;
			-- Rollback just in case ... but only if you can.
			IF XACT_STATE() <> 0 ROLLBACK;

			-- Record the error.
			INSERT [Async].[ErrorLog] (SessionNumber, SessionID, RunID, ExecutionCount, ErrorNumber, ErrorType, ErrorLine, ErrorProcedure, OccurTime, ErrorMessage)
			SELECT @SessionNumber,
				@@SPID,
				@RunID,
				@ExecutionCount,
				ERROR_NUMBER(),
				case ERROR_NUMBER()
					when 1205 then 'Deadlock'
					when 2627 then 'Key Violation'
					when 2601 then 'Unique Index Violation'
					when 3960 then 'Snapshot Update Conflict'
					when 50000 then '(Custom)'
					else ''
				end,
				ERROR_LINE(),
				ERROR_PROCEDURE(),
				SYSDATETIME(),
				ERROR_MESSAGE();

			-- Continue looping instead of rethrowing the error.
		END CATCH;
	END;

	declare @RunSeconds real = round(datediff(MILLISECOND, @Start, SYSDATETIME()) / 1e3, 3)

	-- Prints go into msdb.dbo.sysjobhistory message and reported by [Async].[v_Session].
	PRINT CONCAT(
		'ExecutionCount= ', @ExecutionCount, 
		' Start= ', FORMAT(@Start, 'H:mm:ss.fff'), 
		' Seconds= ', @RunSeconds, ' '
	);
go

create or alter proc [Async].[p_Execute]
	@CommandText  nvarchar(max),
	@Seconds      smallint, -- Seconds to run each session.
	@SessionCount smallint -- Number of jobs to create.
as
	/*
		Creates and executes jobs that all run at the same time.
		That's because each job runs in its own session.
		The sp_start_job command returns imediately 
		even though the job is still running.

		- @CommandText - SQL instructions to get repeatedly executed.
			That command text can contain "[SessionNumber]" and "[ExecutionCount]".
			They get replaced with a number for each job and execution.
		- @Seconds - The number of seconds to keep executing @CommandText.
		- @SessionCount - The number of temporary jobs to be created.

		EXEC [Async].[p_Execute] 'WAITFOR DELAY ''00:00:01.000''; PRINT ''~[SessionNumber]~'';', 5, 5;

		EXEC [Async].[p_WaitUntilDone];

		SELECT distinct * 
		FROM [Async].[v_Sessions] m
		cross apply string_split(m.message, '~') v
		where TRY_CAST(v.value as int) is not null;
	*/
	SET NOCOUNT, XACT_ABORT ON;

	DECLARE @MaxWorkerThreads INT = (
		SELECT max_worker_threads 
		FROM msdb.dbo.syssubsystems 
		WHERE subsystem = 'TSQL'
	);
	DECLARE @MaxWorkerCount INT = (
		SELECT max_workers_count 
		FROM sys.dm_os_sys_info
	);
	DECLARE @JobsRunningCount SMALLINT;
	DECLARE @SessionNumber SMALLINT;
	DECLARE @JobNamePrefix sysname = 'Async Temporary Job - ';
	DECLARE @JobName sysname;
	DECLARE @DatabaseName sysname = DB_NAME();
	DECLARE @Command nvarchar(MAX);

	IF @SessionCount > LEAST(@MaxWorkerThreads, @MaxWorkerCount) / 2e0 
		PRINT 'WARNING: @SessionCount exceeds 50% of max_workers_count OR "TSQL" max_worker_threads.';

	IF @SessionCount > LEAST(@MaxWorkerThreads, @MaxWorkerCount) 
		throw 50000, '@SessionCount exceeds max_workers_count or "TSQL" max_worker_threads.', 1;

	-- The agent stops sometimes.
	if not exists (
		SELECT * FROM sys.dm_server_services
		WHERE servicename LIKE 'SQL Server Agent%'
			and status_desc = 'Running'
	)
	begin;
		throw 50000, 'Restart SQL Server Agent.', 1;
	end;

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Check for jobs running.');

	-- Check if any of the jobs like this are still running.
	EXEC @JobsRunningCount = [Async].[p_CountJobsRunning];

	-- Error out if any are still running.
	IF @JobsRunningCount <> 0 throw 50000, 'A job is still running.', 1;

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Delete jobs.');

	-- Delete these jobs.
	EXEC [Async].[p_DeleteJobs];

	insert [Async].[Run] ([Seconds], SessionCount, StartTime, CommandText)
	values (@Seconds, @SessionCount, sysdatetime(), @CommandText);

	declare @RunID smallint = scope_identity();

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Create a job for each session.');

	-- The command is likely to have single quotes in it.
	SET @CommandText = REPLACE(@CommandText, '''', '''''');

	-- Starting at zero is fine since it gets incremented at the top of the loop.
	SET @SessionNumber = 0;

	-- Using less-than is fine since ... increment.
	WHILE @SessionNumber < @SessionCount BEGIN;
		SET @SessionNumber += 1;

		-- Each job gets its own name.
		SET @JobName = CONCAT(@JobNamePrefix, @SessionNumber);

		-- Create the job.
		EXEC msdb.dbo.sp_add_job 
			@job_name = @JobName;

		-- Get that other proc to execute it in a transaction.
		SET @Command = CONCAT( 
			'EXEC [Async].[p_ExecuteJobStep] ',
			'@CommandText = ''', @CommandText, ''', ',
			'@Seconds = ', @Seconds, ', ',
			'@SessionNumber = ', @SessionNumber, ', ',
			'@RunID = ', @RunID, ';'
		);

		-- Put that command into a single step inside of that job.
		EXEC msdb.dbo.sp_add_jobstep 
			@job_name = @JobName, 
			@step_name = N'Single Job Step', 
			@Command = @Command, 
			@database_name = @DatabaseName;

		-- Creating a job does not set the target server to the obvious choice.
		EXEC msdb.dbo.sp_add_jobserver 
			@job_name = @JobName, 
			@server_name = N'(LOCAL)';
	END; -- End while @SessionNumber <= @SessionCount loop.

	-- Give the agent a half sec chance to catch up on registering jobs.
	WAITFOR DELAY '00:00:00.500';

	-- Jobs are started in a separate loop so that they start closer together.
	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Run the job for each session.');

	TRUNCATE TABLE [Async].[ErrorLog]; -- Starting over! Is that OK?

	SET @SessionNumber = 0;

	WHILE @SessionNumber < @SessionCount BEGIN;
		SET @SessionNumber += 1;

		SET @JobName = CONCAT(@JobNamePrefix, @SessionNumber);

		-- Start it asychronusly.
		EXEC msdb.dbo.sp_start_job @job_name = @JobName;
	END; -- End while @SessionNumber <= @SessionCount

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'All started.');
GO

CREATE OR ALTER PROC [Async].[p_WaitUntilDone]
as
	/*
		Keep looping until all the jobs are done.

		EXEC [Async].[p_WaitUntilDone];
	*/
	SET NOCOUNT, xact_abort ON;

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Start waiting for jobs to end.');

	DECLARE @JobNamePrefix sysname = 'Async Temporary Job - ';
	DECLARE @JobsRunningCount SMALLINT = 1;

	WHILE @JobsRunningCount > 0 BEGIN;
		WAITFOR DELAY '00:00:01.000'; -- Wait a sec.

		-- Check again.
		EXEC @JobsRunningCount = [Async].[p_CountJobsRunning];
	END;

	PRINT CONCAT_WS(' - ', SYSDATETIME(), 'Jobs are all done.');
GO

-- ============================================================================
-- REPORT PROCS AND SUCH
-- ============================================================================

CREATE OR ALTER FUNCTION [Async].[f_IsolationLevel]() 
returns VARCHAR(50)
BEGIN;
	/*
		Returns the name of the transaction isolation level.

		select [Async].[f_IsolationLevel]();

		What about snapshot?

		SELECT name
			, is_accelerated_database_recovery_on
			, snapshot_isolation_state_desc
		FROM sys.databases
	*/
	DECLARE @IsRCSI BIT = (
			SELECT is_read_committed_snapshot_on
			FROM sys.databases
			WHERE database_id = DB_ID()
	);

	RETURN (
		SELECT CHOOSE(
				transaction_isolation_level + 1
				, 'Unspecified'
				, 'Read Uncommitted'
				, IIF(@IsRCSI = 0
					, 'Read Committed'
					, 'Read Committed Snapshot'
				)
				, 'Repeatable Read'
				, 'Serializable'
				, 'Snapshot'
			)
		FROM sys.dm_exec_sessions
		WHERE session_id = @@SPID
	);
END;
go

CREATE or alter view [Async].[v_Sessions] as
	/*
		This view returns a row for each job/session with 6 columns:
			- SessionNumber - It's cut from the job name.
			- RunStatus - 5 text values. It's usually Succeeded or Failed.
			- sql_severity - Severity number of SQL Server error. Usually zero.
			- message - From print statements and error messages.
			- StartTime
			- RunSeconds

		SELECT * FROM [Async].[v_Sessions];

		SELECT * 
		FROM [Async].[v_Sessions] m
		cross apply string_split(m.message, '~') v
		where TRY_CAST(v.value as int) is not null;
	*/
	with 
		history as (
			SELECT CAST(TRIM(SUBSTRING(
					j.[name], 
					LEN('Async Temporary Job - ') + 1
				)) AS INT) AS SessionNumber
				, CHOOSE(h.run_status + 1
					, 'Failed'
					, 'Succeeded'
					, 'Retry'
					, 'Canceled'
					, 'In progress'
				) AS RunStatus
				, h.sql_severity
				, msdb.dbo.agent_datetime(h.run_date, h.run_time) AS JobStart
				, h.run_duration / 10000 * 3600 
					+ h.run_duration % 10000 / 100 
					* 60 + h.run_duration % 100 AS JobSeconds
				, h.[message]
			FROM msdb.dbo.sysjobs j
			JOIN msdb.dbo.sysjobhistory h ON h.job_id = j.job_id
			WHERE j.name LIKE 'Async Temporary Job - %'
				AND step_id = 1
		),
		parsings as (
			-- Split the message to values out. They come from print statements in p_ExecuteJobStep.
			-- Also use LAG() to put the values next to their labels.
			select *
				, LAG([value]) over (partition by SessionNumber order by ordinal) as [Label]
			from history
			cross apply string_split([message], ' ', 1)
		)
	select SessionNumber
		, RunStatus
		, sql_severity
		, try_cast(max(iif([label] = 'ExecutionCount=', value, null)) as int) as ExecutionCount
		, ISNULL(max(iif([label] = 'Start=', value, null)), JobStart) as [Start]
		, ISNULL(try_cast(max(iif([label] = 'Seconds=', value, null)) as real), JobSeconds) as [Seconds]
		, [message]
	from parsings
	group by SessionNumber, RunStatus, sql_severity, JobStart, JobSeconds, [message];
GO

create or alter view [Async].[v_Locks] as
	/*
		Like sp_lock execept decoded.
		Call it while the sessions are running.
		So between Execute and WaitUntilDone.

		WAITFOR DELAY '00:00:01.000';

		select * 
		from [Async].[v_Locks]
		order by TableName, IndexName, SessionID;
	*/
	WITH indexes AS (
		SELECT p.hobt_id, p.object_id, i.name AS IndexName
		FROM sys.indexes i 
		JOIN sys.partitions p
		ON i.object_id = p.object_id AND i.index_id = p.index_id
	)
	SELECT
		CONCAT_WS('.', 
			OBJECT_SCHEMA_NAME(isnull(i.object_id, o.object_id)), 
			OBJECT_NAME(isnull(i.object_id, o.object_id))
		) AS TableName
		, i.IndexName
		, l.request_session_id AS SessionID
		, l.resource_type AS ResourceType
		, l.request_mode AS Mode
		, COUNT(*) AS Occurs
		, t.blocking_session_id AS BlockingSessionID
	FROM sys.dm_tran_locks l
	LEFT JOIN sys.objects o ON o.object_id = l.resource_associated_entity_id -- OBJECT
	LEFT JOIN indexes i ON i.hobt_id = l.resource_associated_entity_id -- KEY, PAGE, RID, HOBT
	LEFT JOIN sys.dm_os_waiting_tasks t ON t.resource_address = l.lock_owner_address
	WHERE resource_database_id = DB_ID()
		and l.resource_type <> 'DATABASE'
		AND isnull(i.object_id, o.object_id) not in (OBJECT_ID('Async.v_Locks'), OBJECT_ID('sys.sysschobjs'))
	GROUP BY l.resource_type
		, l.request_mode
		, l.request_session_id
		, o.object_id
		, i.object_id
		, i.IndexName
		, t.blocking_session_id;
GO

create or alter proc [Async].[p_GetDeadlocks] @MinutesAgo int = 60 as
	/*
		Just a summary of resent deadlocks.
		Deadlocks can take a minute to show up here.
		You're better off going to 
		SSMS > Management > Extended Events > Sessions > system_health > event_file.

		EXEC [Async].[p_GetDeadlocks] 20;
	*/
	SET NOCOUNT, XACT_ABORT ON;

	-- Strip the outer <event> wrapper so the XML is .xdl-ready.
	SELECT IDENTITY(int) AS DeadlockID,
		DATEADD(
			minute, 
			DATEDIFF(minute, SYSUTCDATETIME(), SYSDATETIME()), 
			CAST(timestamp_utc AS datetime2(4))
		) AS DeadlockTime,
		CAST(event_data AS xml).query('/event/data[@name="xml_report"]/value/deadlock') AS XmlReport
	INTO #RawEvents
	FROM sys.fn_xe_file_target_read_file(N'system_health*.xel', NULL, NULL, NULL)
	WHERE object_name = 'xml_deadlock_report'
		AND timestamp_utc > DATEADD(MINUTE, -@MinutesAgo, SYSUTCDATETIME());

	-- Shred sessions, both victims and survivers.
	SELECT e.DeadlockID
		, e.DeadlockTime
		, e.XmlReport
		, p.node.value('@id', 'varchar(50)') AS ProcID
		, p.node.value('@spid', 'int') AS SessionID
		, p.node.value('@isolationlevel', 'varchar(50)') AS IsolationLevel
		, p.node.value('(executionStack/frame/@line)[1]', 'int') AS Line
		, ISNULL(
			p.node.value('(executionStack/frame)[1]', 'nvarchar(max)'), 
			p.node.value('(inputbuf)[1]', 'nvarchar(max)')
		) AS SQLText
	INTO #SessionNodes
	FROM #RawEvents e
	CROSS APPLY e.XmlReport.nodes('/deadlock/process-list/process') AS p(node);

	-- Shred resources, both granted and requested.
	SELECT e.DeadlockID,
		r.node.value('local-name(.)', 'varchar(30)') AS LockType,
		CONCAT_WS('.',
			PARSENAME(r.node.value('@objectname', 'sysname'), 2),
			PARSENAME(r.node.value('@objectname', 'sysname'), 1),
			r.node.value('@indexname', 'sysname')
		) AS ObjectName,
		r.node.value('(owner-list/owner/@id)[1]', 'varchar(50)') AS OwnerID,
		r.node.value('(owner-list/owner/@mode)[1]', 'varchar(20)') AS OwnerMode,
		r.node.value('(waiter-list/waiter/@id)[1]', 'varchar(50)') AS WaiterID,
		r.node.value('(waiter-list/waiter/@mode)[1]', 'varchar(20)') AS WaiterMode
	INTO #LockNodes
	FROM #RawEvents e
	CROSS APPLY e.XmlReport.nodes('/deadlock/resource-list/*') AS r(node);

	-- Output a row for each deadlock and session.
	-- Resources, granted and requested, are strung together as individual columns.
	SELECT s.DeadlockID,
		FORMAT(s.DeadlockTime, 'HH:mm:ss.fff') as DeadlockTime,
		s.SessionID,
		IIF(
			s.XmlReport.exist('/deadlock/victim-list/victimProcess[@id=sql:column("s.ProcID")]') = 1, 
			'Victim', 
			''
		) AS [Status],
		ISNULL(o.Granted, '(none)') as Granted,
		w.Requesting,
		LEFT(s.IsolationLevel, CHARINDEX(' (', s.IsolationLevel + ' (') - 1) as IsolationLevel,
		s.Line,
		s.SQLText
	FROM #SessionNodes s
	OUTER APPLY (
		SELECT STRING_AGG(CONCAT(LockType, ':', ObjectName, '(', OwnerMode, ')'), ', ') AS Granted 
		FROM #LockNodes l 
		WHERE l.DeadlockID = s.DeadlockID AND l.OwnerID = s.ProcID
	) o
	OUTER APPLY (
		SELECT STRING_AGG(CONCAT(LockType, ':', ObjectName, '(', WaiterMode, ')'), ', ') AS Requesting 
		FROM #LockNodes l 
		WHERE l.DeadlockID = s.DeadlockID AND l.WaiterID = s.ProcID
	) w
	ORDER BY s.DeadlockID DESC, [Status] DESC, s.SessionID;
GO

create or alter function [Async].[f_IndexPhysicalStats] (
	@TableName sysname -- NULL means all tables.
)
returns table return
	/*
		SELECT * 
		FROM [Async].[f_IndexPhysicalStats](NULL) 
		ORDER BY TableName, IndexType, IndexName;
	*/
	SELECT concat_ws('.', OBJECT_SCHEMA_NAME(s.object_id), OBJECT_NAME(s.object_id)) as TableName
		, i.name as IndexName
		, IIF(i.is_unique = 1, 'UNIQUE ', '') + i.type_desc as IndexType
		, round(s.avg_fragmentation_in_percent, 1) as Frag
		, round(s.avg_page_space_used_in_percent, 1) as Fullness
		, s.page_count as [Pages]
		, s.record_count as [Rows]
		, round(s.record_count * 1e0 / nullif(s.page_count, 0), 1) as RowsPerPage
		, floor(s.record_count * 100e0 / nullif(s.page_count, 0) / s.avg_page_space_used_in_percent) as SlotsPerPage
	FROM sys.dm_db_index_physical_stats(db_id(), OBJECT_ID(@TableName), null, null, 'DETAILED') s
	join sys.indexes i on s.object_id = i.object_id and s.index_id = i.index_id
	where s.index_level = 0;
go

with p as (
	select p.object_id,
		STRING_AGG(concat(
			ISNULL(nullif(p.name, ''), '(return value)'), ' ',
			TYPE_NAME(p.user_type_id),
			p.max_length
		), ', ') within group (order by p.parameter_id) as Parameters
	from sys.parameters p
	where OBJECT_SCHEMA_NAME(p.object_id) = 'Async'
	group by p.object_id
)
select CONCAT_WS('.', OBJECT_SCHEMA_NAME(o.object_id), OBJECT_NAME(o.parent_object_id), o.name) as Thing
	, left(o.type_desc, 22) as ThingType
	, DATEDIFF(MINUTE, o.modify_date, SYSDATETIME()) as MinsOld
	, Parameters
from sys.objects o
left join p on p.object_id = o.object_id
where o.parent_object_id = 0
	and (
		schema_id = SCHEMA_ID('Async')
		or o.modify_date > DATEADD(second, -1, SYSDATETIME())
	)
order by Thing;


