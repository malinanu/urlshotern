# Database Migration Runner (PowerShell)
# Automatically applies pending migrations in order

param(
    [string]$MigrationsDir = (Join-Path "configs" "migrations"),
    [string]$DbHost = "localhost",
    [string]$DbPort = "5432",
    [string]$DbUser = "urlshortener",
    [string]$DbName = "urlshortener_db",
    [string]$DbPassword = "securepassword",
    [string]$BaseSchemaFile = (Join-Path "configs" "database.sql")
)

Write-Host "🔄 Starting database migrations..." -ForegroundColor Cyan
Write-Host "📁 Migrations directory: $MigrationsDir"
Write-Host "🗄️  Database: $DbName on ${DbHost}:${DbPort}"

# Set environment variable for PostgreSQL password
$env:PGPASSWORD = $DbPassword

try {
    # Wait for database to be ready
    Write-Host "⏳ Waiting for database to be ready..." -ForegroundColor Yellow
    $maxAttempts = 30
    $attempt = 0

    while ($attempt -lt $maxAttempts) {
        try {
            $null = & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -c '\q' 2>&1
            if ($LASTEXITCODE -eq 0) {
                Write-Host "✅ Database is ready!" -ForegroundColor Green
                break
            }
        }
        catch {
            # Database not ready
        }

        $attempt++
        Write-Host "   Database is unavailable - sleeping (attempt $attempt/$maxAttempts)"
        Start-Sleep -Seconds 2
    }

    if ($attempt -eq $maxAttempts) {
        Write-Host "❌ Database failed to become ready!" -ForegroundColor Red
        exit 1
    }

    # Create schema_migrations table if it doesn't exist
    Write-Host "📋 Ensuring schema_migrations table exists..."
    $createTableSql = @"
CREATE TABLE IF NOT EXISTS schema_migrations (
    version VARCHAR(14) PRIMARY KEY,
    applied_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
);
"@

    $createTableSql | & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1
    if ($LASTEXITCODE -ne 0) {
        Write-Host "❌ Failed to ensure schema_migrations table exists!" -ForegroundColor Red
        exit 1
    }

    # Bootstrap brand-new database with base schema if schema_migrations is empty and users table does not exist
    $migrationCountRaw = & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -t -A -c "SELECT count(*) FROM schema_migrations;"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "❌ Failed to query schema_migrations count!" -ForegroundColor Red
        exit 1
    }
    $migrationCount = ($migrationCountRaw | Out-String).Trim()

    $usersTableRaw = & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -t -A -c "SELECT to_regclass('users');"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "❌ Failed to check base schema existence!" -ForegroundColor Red
        exit 1
    }
    $usersTable = ($usersTableRaw | Out-String).Trim()

    if ($migrationCount -eq "0" -and [string]::IsNullOrEmpty($usersTable)) {
        if (-not (Test-Path -Path $BaseSchemaFile -PathType Leaf)) {
            Write-Host "❌ Base schema file not found: $BaseSchemaFile" -ForegroundColor Red
            exit 1
        }
        Write-Host "🏗️  Fresh database detected — loading base schema from $BaseSchemaFile..." -ForegroundColor Yellow
        & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -f $BaseSchemaFile
        if ($LASTEXITCODE -ne 0) {
            Write-Host "❌ Failed to load base schema from $BaseSchemaFile!" -ForegroundColor Red
            exit 1
        }
        Write-Host "✅ Base schema loaded successfully!" -ForegroundColor Green
    }

    # Get list of applied migrations
    $appliedRaw = & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -t -A -c "SELECT version FROM schema_migrations ORDER BY version;"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "❌ Failed to query applied migrations!" -ForegroundColor Red
        exit 1
    }
    $appliedMigrations = $appliedRaw | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne "" }

    # Find all *_up.sql migration files
    if (-not (Test-Path -Path $MigrationsDir -PathType Container)) {
        Write-Host "❌ Migrations directory not found: $MigrationsDir" -ForegroundColor Red
        exit 1
    }
    $migrationFiles = Get-ChildItem -Path $MigrationsDir -Filter "*_up.sql" | Sort-Object Name

    $migrationsApplied = 0
    $migrationsSkipped = 0

    foreach ($file in $migrationFiles) {
        # Extract version number from filename
        if ($file.Name -match '^(\d+)_') {
            $version = $matches[1]
        }
        else {
            continue
        }

        # Check if migration has already been applied
        if ($appliedMigrations -contains $version) {
            Write-Host "⏭️  Migration $version already applied, skipping..." -ForegroundColor Gray
            $migrationsSkipped++
            continue
        }

        Write-Host "🔧 Applying migration ${version}: $($file.Name)" -ForegroundColor Yellow

        # Apply the migration
        & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -e -f $file.FullName

        if ($LASTEXITCODE -eq 0) {
            # Record the migration
            & psql -h $DbHost -p $DbPort -U $DbUser -d $DbName -w -v ON_ERROR_STOP=1 -c "INSERT INTO schema_migrations (version) VALUES ('$version') ON CONFLICT DO NOTHING;"
            if ($LASTEXITCODE -ne 0) {
                Write-Host "   ❌ Failed to record migration $version in schema_migrations!" -ForegroundColor Red
                exit 1
            }
            Write-Host "   ✅ Migration $version applied successfully" -ForegroundColor Green
            $migrationsApplied++
        }
        else {
            Write-Host "   ❌ Migration $version failed!" -ForegroundColor Red
            exit 1
        }
    }

    Write-Host ""
    Write-Host "🎉 Migration complete!" -ForegroundColor Green
    Write-Host "   Applied: $migrationsApplied"
    Write-Host "   Skipped: $migrationsSkipped"
    Write-Host ""
}
finally {
    # Clear password
    Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue
}
