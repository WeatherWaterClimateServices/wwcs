# One-off SQL scripts

Scripts in this directory are applied **manually**, never by `createdb.sh`
(which only globs `*.sql` in the parent directory). Each script is
self-contained: run it as documented in its header, and verify its output
before any follow-up action.
