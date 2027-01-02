# AsyncExecute
## A SQL native high-concurrency stress-test harness
It uses agent jobs to spawn sessions. The harness is all in a single script that also creates monitoring tools that write to logs. 

## Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];
```
[Async].[p_Execute] creates and runs all the jobs. Control returns to the SQL script while those jobs execute @CommandText repeatedly. [Async].[p_WaitUntilDone] waits for all the jobs to complete.

It's useful for finding:
- Performance improvements
- Blocking caused by lock and latch contention
- Deadlocks and bugs in retry logic
- Race conditions
- Read phenomena like dirty or phantom reads

When you run the script, you get results like this that lists all the objects in the Async schema. It's useful for spotting installation issues. Examine the MinsOld column. Only Async.Run shows an age. That's because it does not get recreated like every other object.

| Thing | type_desc | MinsOld | Parameters |
| :--- | :--- | :---: | :--- |
| `Async.AppSetting` | `USER_TABLE` | 0 | |
| `Async.ErrorLog` | `USER_TABLE` | 0 | |
| `Async.f_IndexPhysicalStats` | `SQL_INLINE_TABLE_VALUED_FUNCTION` | 0 | `@TableName sysname256` |
| `Async.f_IsolationLevel` | `SQL_SCALAR_FUNCTION` | 0 | `(return value) varchar50` |
| `Async.p_CountJobsRunning` | `SQL_STORED_PROCEDURE` | 0 | |
| `Async.p_DeleteJobs` | `SQL_STORED_PROCEDURE` | 0 | |
| `Async.p_Execute` | `SQL_STORED_PROCEDURE` | 0 | `@CommandText nvarchar-1, @Secon ...` |
| `Async.p_ExecuteJobStep` | `SQL_STORED_PROCEDURE` | 0 | `@CommandText nvarchar-1, @Secon ...` |
| `Async.p_GetAppSetting` | `SQL_SCALAR_FUNCTION` | 0 | `(return value) int4, @AppSettin ...` |
| `Async.p_GetDeadlocks` | `SQL_STORED_PROCEDURE` | 0 | `@MinutesAgo int4` |
| `Async.p_WaitUntilDone` | `SQL_STORED_PROCEDURE` | 0 | `NULL` |
| `Async.Run` | `USER_TABLE` | 56 | |
| `Async.v_Locks` | `VIEW` | 0 | |
| `Async.v_Sessions` | `VIEW` | 0 | |


# Features
- [[Async].[ErrorLog]](#[Async].[ErrorLog]) - Error table
- [[Async].[v_Sessions]](#[Async].[v_Sessions]) - A report on all the jobs
- [[Async].[p_DeleteJobs]](#[Async].[p_DeleteJobs]) - Clean up all the jobs
- [[Async].[v_Locks]](#[Async].[v_Locks]) - Like sp_locks and sys.dm_tran_locks except friendlier
- [[Async].[p_GetDeadlocks]](#[Async].[p_GetDeadlocks])
- [[Async].[f_IsolationLevel]](#asyncf_isolationlevel)
- [@CommandText placeholders](#commandtext-placeholders)
- [SessionNumber](#SessionNumber)
- [ExecutionCount](#ExecutionCount)

## [Async].[ErrorLog]
This table holds the errors that occur during execution. The table gets truncated at the start.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];

select * from [Async].[ErrorLog];
```
### Columns
- **ErrorLogID** - identity
- **SessionNumber** - Sequential number used in the name of the jobs
- **SessionID** - @@SPID
- **ExecutionCount** - Loop number
- **ErrorNumber** - ERROR_NUMBER()
- **ErrorType** - Short version of message.
- **ErrorLine** - ERROR_LINE()
- **ErrorProcedure** - ERROR_PROCEDURE()
- **OccurDate**
- **ErrorMessage** - ERROR_MESSAGE()

## [Async].[v_Sessions]
This view returns a row for each job/session.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];

select * from [Async].[ErrorLog];

select * from [Async].[v_Sessions];
```
### Columns
* **SessionNumber** - It's cut from the job name.
* **RunStatus** - 5 text values. It's usually Succeeded or Failed.
* **sql_severity** - Severity number of SQL Server error. Usually zero.
* **message** - From print statements and error messages.
* **StartTime**
* **RunSeconds**

## [Async].[p_DeleteJobs]
This proc cleans up all the jobs. WARNING: It deletes jobs even if they're still running. 
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];

select * from [Async].[ErrorLog];

select * from [Async].[v_Sessions];

EXEC [Async].[p_DeleteJobs];
```

## [Async].[v_Locks]
This view is similar to sp_locks or sys.dm_tran_locks except friendlier.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;
	
WAITFOR DELAY '00:00:01.000';

select * from [Async].[v_Locks];

EXEC [Async].[p_WaitUntilDone];
```
### Columns
- TableName
- IndexName
- SessionID
- ResourceType
- Mode
- Occurs
- BlockingSessionID

## [Async].[p_GetDeadlocks]
This proc parses the deadlock XML into a resultset. There's one row for each deadlock and session participating in the deadlock. It's just a summary. For more see SSMS Object Explorer > Management > Extended Events > Sessions > system_health > event_file > View Target Data > XML_Readlock_Report. It might take half a minute for it to show up.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];
	
WAITFOR DELAY '00:00:30.000';

EXEC [Async].[p_GetDeadlocks] @MinutesAgo = 5;
```
### Columns
- **DeadlockID**
- **DeadlockTime**
- **SessionID** - @@GUID
- **Status** - "Victim" or blank.
- **Granted** - The list of resources owned/granted to the session.
- **Requesting** - The list of resources requested and waiting in the session.
- **IsolationLevel**
- **Line** - Line number in batch or proc.
- **SQLText** - The statement participating in the deadlock.

## [Async].[f_IsolationLevel]
This scalar function returns text describing the current transaction isolation level.
```sql
select [Async].[f_IsolationLevel]();
```
### Return values:
- Unspecified
- Read Uncommitted
- Read Committed
- Read Committed Snapshot
- Repeatable Read
- Serializable
- Snapshot

## @CommandText placeholders
@CommandText can contain "[SessionNumber]" and "[ExecutionCount]". They get replaced with a number for each job and execution.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'WAITFOR DELAY ''00:00:01.000''; PRINT ''~[SessionNumber]~[ExecutionCount]~'';',
		@Seconds = 5,
		@SessionCount = 5;

EXEC [Async].[p_WaitUntilDone];

SELECT SessionNumber
	, RunStatus
	, ExecutionCount
	, [Start]
	, [Seconds]
	, (ordinal + 1) / 3
	, max(iif(ordinal % 3 = 2, value, null)) as SessionNumberV2
	, max(iif(ordinal % 3 = 0, value, null)) as ExecutionCount
FROM [Async].[v_Sessions] m
cross apply string_split(m.message, '~', 1) v
where ordinal > 1
group by SessionNumber, RunStatus, ExecutionCount, [Start], [Seconds], (ordinal + 1) / 3;
```

## SessionNumber
Unlike SessionID or SPIDs, SessionNumbers are sequential. Each job gets a SessionNumber. That number is in the ErrorLog table and v_Sessions. The code in @CommandText can retrieve that number 2 ways. Either as a placeholder in the @CommandText as described above or as a SESSION_CONTEXT.
```sql
declare @SessionNumber int = cast(SESSION_CONTEXT(N'SessionNumber') as int);
```

## ExecutionCount
Each execution of @CommandText within a session gets a sequensial count named ExecutionCount. It's in the ErrorLog table as a total. Each job gets a SessionNumber. The code in @CommandText can retrieve that number 2 ways. Either as a placeholder in the @CommandText as described above or as a SESSION_CONTEXT.
```sql
declare @ExecutionCount int = cast(SESSION_CONTEXT(N'ExecutionCount') as int);
```

# How it all functions

| **Part** | **Description** |
| --- | --- |
| **[Async].[p_Execute]** | Creates and starts all the jobs. |
| **Each Agent Job** | Executes [Async].[p_ExecuteJobStep]. |
| **[Async].[p_ExecuteJobStep]** | Executes @CommandText over and over again. |
| **[Async].[p_WaitUntilDone]** | Waits until all the jobs have completed. |

```mermaid
sequenceDiagram
    autonumber
    actor Caller as Caller Session
    participant Exec as p_Execute
    participant Agent as SQL Server Agent
    participant Step as p_ExecuteJobStep (N Workers)
    participant Wait as p_WaitUntilDone

    Caller->>Exec: EXEC p_Execute
    
    loop 1 to @SessionCount
        Exec->>Agent: sp_add_job
    end

    loop 1 to @SessionCount
        Exec->>Agent: sp_start_job (Asynchronous)
        Agent-->>Exec: Returns immediately
    end

    Exec-->>Caller: Returns control while jobs run in parallel

    par Parallel Execution (N Concurrent Sessions)
        loop While Elapsed < @Seconds
            Agent->>Step: Executes job step in isolated SPID
            Step->>Step: EXEC (@CommandText)
        end
    and Synchronous Polling
        Caller->>Wait: EXEC p_WaitUntilDone
        loop Every 1 Second Until Running Count = 0
            Wait->>Agent: Query sysjobactivity (p_CountJobsRunning)
            Agent-->>Wait: Active job count
        end
        Wait-->>Caller: Returns once all jobs finish
    end
```
