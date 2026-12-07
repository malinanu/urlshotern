package migrations

import (
	"os"
	"strings"
	"testing"
	"testing/fstest"
)

// TestMigrationNumbersAreUnique is the CI gate: it fails when a new _up.sql
// file reuses a migration number, or when a file name would trip up
// scripts/run-migrations.sh.
func TestMigrationNumbersAreUnique(t *testing.T) {
	problems, err := CheckNumbering(os.DirFS("../../configs/migrations"), KnownDuplicates)
	if err != nil {
		t.Fatalf("reading configs/migrations: %v", err)
	}
	for _, p := range problems {
		t.Error(p)
	}
}

func TestCheckNumbering(t *testing.T) {
	file := &fstest.MapFile{Data: []byte("SELECT 1;\n")}
	known := map[string][]string{"002": {"002_a_up.sql", "002_b_up.sql"}}

	cases := []struct {
		name  string
		files []string
		wantN int      // number of problems expected
		want  []string // substrings that must appear among the problems
	}{
		{
			name:  "unique numbers pass",
			files: []string{"001_a_up.sql", "001_a_down.sql", "002_a_up.sql", "002_b_up.sql", "003_c_up.sql"},
		},
		{
			name:  "new duplicate fails and names the next free number",
			files: []string{"002_a_up.sql", "002_b_up.sql", "048_x_up.sql", "048_y_up.sql", "049_z_up.sql"},
			wantN: 1,
			want:  []string{"number 048 is used by 2 _up.sql files (048_x_up.sql, 048_y_up.sql)", "Renumber the new file to 050"},
		},
		{
			name:  "third file on an allowlisted number fails",
			files: []string{"002_a_up.sql", "002_b_up.sql", "002_c_up.sql"},
			wantN: 1,
			want:  []string{"number 002 is used by 3 _up.sql files"},
		},
		{
			name:  "allowlisted number with a different second file fails",
			files: []string{"002_a_up.sql", "002_other_up.sql"},
			wantN: 1,
			want:  []string{"number 002 is used by 2 _up.sql files (002_a_up.sql, 002_other_up.sql)"},
		},
		{
			name:  "stale allowlist entry fails",
			files: []string{"002_a_up.sql", "003_b_up.sql"},
			wantN: 1,
			want:  []string{"KnownDuplicates lists 002"},
		},
		{
			name:  "duplicates in subdirectories count, as the runner uses find",
			files: []string{"002_a_up.sql", "002_b_up.sql", "010_a_up.sql", "old/010_b_up.sql"},
			wantN: 1,
			want:  []string{"number 010 is used by 2"},
		},
		{
			name:  "down files may share numbers",
			files: []string{"002_a_up.sql", "002_b_up.sql", "005_a_up.sql", "005_a_down.sql", "005_b_down.sql"},
		},
		{
			name: "bad names fail",
			files: []string{"002_a_up.sql", "002_b_up.sql",
				"48_two_digits_up.sql", "1000_four_digits_up.sql", "no_number_up.sql", "051_Mixed Case_up.sql"},
			wantN: 4,
			want:  []string{"1000_four_digits_up.sql", "48_two_digits_up.sql", "051_Mixed Case_up.sql", "no_number_up.sql"},
		},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			fsys := fstest.MapFS{}
			for _, f := range tc.files {
				fsys[f] = file
			}
			got, err := CheckNumbering(fsys, known)
			if err != nil {
				t.Fatal(err)
			}
			if len(got) != tc.wantN {
				t.Fatalf("want %d problems, got %d:\n%s", tc.wantN, len(got), strings.Join(got, "\n"))
			}
			joined := strings.Join(got, "\n")
			for _, w := range tc.want {
				if !strings.Contains(joined, w) {
					t.Errorf("want a problem containing %q, got:\n%s", w, joined)
				}
			}
		})
	}
}
