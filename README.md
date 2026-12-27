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
It's useful for finding:
- Blocking caused by lock and latch contention.
- Deadlocks and retry logic.
- Race conditions.
- Read phenomena like dirty or phantom reads.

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

# Featurs
## [Async].[ErrorLog]
asdfg
## [Async].[v_Sessions]
asgf
