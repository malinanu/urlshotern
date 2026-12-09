// Package migrations checks the SQL migration files in configs/migrations
// against the rules that scripts/run-migrations.sh depends on.
//
// The runner records a migration in schema_migrations by its numeric prefix
// only (002_polar_integration_up.sql is recorded as "002"), reads that table
// once before it starts, and runs the *_up.sql files in sorted order. So when
// two _up.sql files share a number, the file that reaches a database in a
// later deploy than its twin is skipped as "already applied", with no error.
// That is how production missed 031_fix_admin_cms_permissions and
// 048_microsite_published_version. CheckNumbering makes a new shared number a
// test failure instead.
package migrations

import (
	"fmt"
	"io/fs"
	"regexp"
	"sort"
	"strconv"
	"strings"
)

// KnownDuplicates lists the numbers that two _up.sql files already share,
// with the exact files involved. These files have run on existing databases
// and their numbers are recorded in schema_migrations, so they cannot be
// renamed. Nothing may be added to this list: give a new migration the next
// free number instead. See docs/DATABASE_MIGRATIONS.md for what happened to
// each pair in production.
var KnownDuplicates = map[string][]string{
	"002": {"002_fix_api_keys_schema_up.sql", "002_polar_integration_up.sql"},
	"003": {"003_fix_api_keys_id_type_up.sql", "003_performance_optimization_up.sql"},
	"031": {"031_fix_admin_cms_permissions_up.sql", "031_migrate_admins_to_rbac_up.sql"},
}

// upFileName is the shape every *_up.sql file must have. Exactly three digits,
// because the runner compares versions as strings and orders files with a
// plain sort, so "48" and "048" would be different versions and "1000_" would
// sort before "999_". Lowercase letters, digits and underscores only, because
// the runner splits its file list on whitespace.
var upFileName = regexp.MustCompile(`^([0-9]{3})_[a-z0-9_]+_up\.sql$`)

// CheckNumbering walks fsys the way the runner does (every *_up.sql file, in
// subdirectories too) and returns one message per problem, or nil:
//   - an _up.sql file whose name does not match upFileName
//   - a number used by more than one _up.sql file, unless known lists that
//     number with exactly those files
//   - an entry in known that no longer matches the files on disk, so the
//     allowlist cannot quietly go stale or cover a different file later
func CheckNumbering(fsys fs.FS, known map[string][]string) ([]string, error) {
	byVersion := map[string][]string{}
	var problems []string
	highest := -1

	err := fs.WalkDir(fsys, ".", func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		name := d.Name()
		if d.IsDir() || !strings.HasSuffix(name, "_up.sql") {
			return nil
		}
		m := upFileName.FindStringSubmatch(name)
		if m == nil {
			problems = append(problems, fmt.Sprintf(
				"%s: name must be NNN_lowercase_words_up.sql with a three-digit number; "+
					"scripts/run-migrations.sh would skip, misorder or mis-split this file", p))
			return nil
		}
		version := m[1]
		byVersion[version] = append(byVersion[version], name)
		if n, convErr := strconv.Atoi(version); convErr == nil && n > highest {
			highest = n
		}
		return nil
	})
	if err != nil {
		return nil, err
	}

	next := fmt.Sprintf("%03d", highest+1)
	versions := make([]string, 0, len(byVersion))
	for v := range byVersion {
		versions = append(versions, v)
	}
	sort.Strings(versions)

	for _, v := range versions {
		files := byVersion[v]
		sort.Strings(files)
		if len(files) < 2 {
			continue
		}
		if allowed, ok := known[v]; ok && sameFiles(files, allowed) {
			continue
		}
		problems = append(problems, fmt.Sprintf(
			"number %s is used by %d _up.sql files (%s). scripts/run-migrations.sh records only the number, "+
				"so on any database that already has %s the other file is skipped as \"already applied\". "+
				"Renumber the new file to %s (the next free number)",
			v, len(files), strings.Join(files, ", "), v, next))
	}

	// An allowlist entry whose number no longer has two files is stale: drop
	// it rather than leave room for a different file to reuse the number.
	knownVersions := make([]string, 0, len(known))
	for v := range known {
		knownVersions = append(knownVersions, v)
	}
	sort.Strings(knownVersions)
	for _, v := range knownVersions {
		if files := byVersion[v]; len(files) < 2 {
			problems = append(problems, fmt.Sprintf(
				"KnownDuplicates lists %s as %s, but the directory has %s; remove the entry "+
					"(and never rename a migration that has already run in production)",
				v, strings.Join(known[v], ", "), describe(files)))
		}
	}

	return problems, nil
}

func sameFiles(got, want []string) bool {
	if len(got) != len(want) {
		return false
	}
	g := append([]string(nil), got...)
	w := append([]string(nil), want...)
	sort.Strings(g)
	sort.Strings(w)
	for i := range g {
		if g[i] != w[i] {
			return false
		}
	}
	return true
}

func describe(files []string) string {
	if len(files) == 0 {
		return "no file with that number"
	}
	return strings.Join(files, ", ")
}
