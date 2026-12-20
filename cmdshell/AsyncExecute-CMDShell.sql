EXEC sp_configure 'show advanced options', 1;
RECONFIGURE;
EXEC sp_configure 'xp_cmdshell', 1;
RECONFIGURE;
GO

-- 2. Launch 5 concurrent sessions executing your stored procedure
DECLARE @i INT = 1;
DECLARE @cmd VARCHAR(500);

WHILE @i <= 5
BEGIN
    SET @cmd = 'START /B sqlcmd -S localhost -d YourDatabase -E -Q "EXEC dbo.YourProc;"';
    EXEC xp_cmdshell @cmd, NO_OUTPUT;
    SET @i += 1;
END

