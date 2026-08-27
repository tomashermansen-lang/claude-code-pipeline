# sandbox-pilot

This directory is a **throwaway smoke-test artefact** created by the
`pilot-init-sandbox` task in the `pipeline-smoke-test` plan. Its lifetime
is exactly one plan run.

## Teardown

Phase 5 (`pilot-cleanup-sandbox`) removes this entire `sandbox-pilot/`
directory when the plan completes. Do not add files here that you wish to keep.
