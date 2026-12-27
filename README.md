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
- Deadlocks and retry logic
- Race conditions
- Read phenomena like dirty or phantom reads

# Features
- [[Async].[ErrorLog]](#[Async].[ErrorLog])
- [[Async].[v_Sessions]](#[Async].[v_Sessions])
- [[Async].[p_DeleteJobs]](#[Async].[p_DeleteJobs])
- [[Async].[v_Locks]](#[Async].[v_Locks])
- [[Async].[p_GetDeadlocks]](#[Async].[p_GetDeadlocks])
- [[Async].[f_IsolationLevel]()](#[Async].[f_IsolationLevel]())
- jhgf
- [[Async].[p_CountJobsRunning]](#[Async].[p_CountJobsRunning])

## [Async].[ErrorLog]
This table holds the errors that occur during execution. The table gets truncated at the start.
### Example
```sql
EXEC [Async].[p_Execute]
		@CommandText = 'EXEC [dbo].[p_LockContentionTest];',
		@Seconds = 5,
		@SessionCount = 100;

EXEC [Async].[p_WaitUntilDone];

EXEC [Async].[ErrorLog];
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

EXEC [Async].[ErrorLog];

EXEC [Async].[v_Sessions];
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

EXEC [Async].[ErrorLog];

EXEC [Async].[v_Sessions];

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

## [Async].[f_IsolationLevel]()
This scalar function returns text describing the current transaction isolation level.
- Unspecified
- Read Uncommitted
- Read Committed
- Read Committed Snapshot
- Repeatable Read
- Serializable
- Snapshot






# How it functions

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
