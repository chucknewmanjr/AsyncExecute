# AsyncExecute
## A SQL native high-concurrency stress-test harness
It uses agency jobs to spawn sessions. The harness is all in a single script that also creates monitoring tools that write to logs.
- Orchestrator
- Launch Loop
- Teardown

```mermaid
sequenceDiagram
    autonumber
    actor Caller as Caller Session
    participant Exec as Async.p_Execute
    participant Agent as SQL Server Agent (msdb)
    participant Step as Async.p_ExecuteJobStep (N Workers)
    participant Wait as Async.p_WaitUntilDone

    Caller->>Exec: EXEC p_Execute(@CommandText, @Seconds, @SessionCount)
    
    loop 1 to @SessionCount
        Exec->>Agent: sp_add_job / sp_add_jobstep / sp_add_jobserver
        Note right of Agent: Creates temporary job<br/>with [SessionNumber] injected
    end

    loop 1 to @SessionCount (Rapid Fire)
        Exec->>Agent: sp_start_job (Asynchronous)
        Agent-->>Exec: Returns immediately
    end

    Exec-->>Caller: Returns control while jobs run in parallel

    par Parallel Execution (N Concurrent Sessions)
        loop While Elapsed < @Seconds
            Agent->>Step: Executes job step in isolated SPID
            Step->>Step: EXEC (@CommandText)
        end
        Step-->>Agent: PRINT ExecutionCount (Saved to sysjobhistory)
    and Synchronous Polling
        Caller->>Wait: EXEC p_WaitUntilDone
        loop Every 1 Second Until Running Count = 0
            Wait->>Agent: Query sysjobactivity (p_CountJobsRunning)
            Agent-->>Wait: Active job count
        end
        Wait-->>Caller: Returns once all jobs finish
    end
```

