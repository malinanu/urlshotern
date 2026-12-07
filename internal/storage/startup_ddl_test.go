package storage

import (
	"os"
	"testing"

	"github.com/URLshorter/url-shortener/configs"
)

// TestStartupDDLOnMigratedDatabase runs what the app does to the database when
// it starts (cmd/server/main.go): NewPostgresStorage, whose initTables creates
// and alters the app's own tables, then SeedDefaultStaticPages and
// ReconcileAdminFlags. It is meant for a database that scripts/run-migrations.sh
// has just migrated, so it runs only when STARTUP_DDL_TEST=1;
// scripts/test-fresh-database.sh sets that up against a brand-new database.
//
// It connects with the same DB_* variables as the app and changes the schema,
// so never point it at a database you care about.
func TestStartupDDLOnMigratedDatabase(t *testing.T) {
	if os.Getenv("STARTUP_DDL_TEST") != "1" {
		t.Skip("set STARTUP_DDL_TEST=1 and DB_* to run against a freshly migrated database (see scripts/test-fresh-database.sh)")
	}

	cfg := &configs.Config{
		DBHost:            envOr("DB_HOST", "localhost"),
		DBPort:            envOr("DB_PORT", "5432"),
		DBUser:            envOr("DB_USER", "urlshortener"),
		DBPassword:        os.Getenv("DB_PASSWORD"),
		DBName:            envOr("DB_NAME", "urlshortener_db"),
		DBSSLMode:         envOr("DB_SSLMODE", "disable"),
		DBMaxConns:        5,
		DBMaxIdleConns:    2,
		DBConnMaxLifetime: 60,
		DBConnMaxIdleTime: 60,
	}

	// Twice, because the app runs all of this on every start: the second
	// round is a container restart against the same database.
	for round := 1; round <= 2; round++ {
		db, err := NewPostgresStorage(cfg)
		if err != nil {
			t.Fatalf("start %d: startup DDL failed: %v", round, err)
		}
		// main.go only logs these two, but on a database built from the
		// migrations they must work; a failure here is a schema mismatch.
		if err := db.SeedDefaultStaticPages(); err != nil {
			t.Errorf("start %d: SeedDefaultStaticPages: %v", round, err)
		}
		if err := db.ReconcileAdminFlags(); err != nil {
			t.Errorf("start %d: ReconcileAdminFlags: %v", round, err)
		}
		if err := db.Close(); err != nil {
			t.Errorf("start %d: close: %v", round, err)
		}
	}
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
