# Known upstream limitations (0.3.23)

## 1. `test-qm-currentness.ps1` defaults to a staged dir this box does not use

The gate defaults `-StagedDir 'deploy/client-bundle/qm-pacgate'`, but this box runs
qm from `deploy/qm-pacgate` (verified from the container label
`com.docker.compose.project.working_dir`). Measured 2026-12-13: the gate exits
2 CANNOT CHECK on a machine that IS running qm. That is a false negative, not a pass.

Not patched: the default is correct for a fresh install, and the gate is upstream's.
Run it explicitly when needed:

    pwsh -File scripts/test-qm-currentness.ps1 -StagedDir deploy/qm-pacgate

## 2. `setup-qm.ps1` passed the wrong `-StagedDir` to the sandbox keeper

FIXED locally (see the comment at the call site). Upstream passes `$PSScriptRoot`
(`<bundle>`), but the keeper resolves `<StagedDir>/compose.qm.yaml`, which does not
exist there. Measured both ways:

    -StagedDir <bundle>      -> CANNOT CHECK: no compose.qm.yaml
    -StagedDir <qm-pacgate>  -> resolves the image, real diagnosis

Consequence upstream: the keeper exits 2 on every machine, so the sandbox image
stays unowned and a prune collects it. This box lost that image twice.
