# Tests

`test-tpm-fde-doctor.sh` is an offline harness for `../tpm-fde-doctor.sh`.

It builds a throw-away fake environment (fake `PATH`, fake kernels/systemd
versions, fake LUKS/TPM/bootloader output, fake config files) and runs the
diagnostic through 163 assertions. It never touches the real system.

```bash
./test/test-tpm-fde-doctor.sh       # quiet
./test/test-tpm-fde-doctor.sh -v    # echo each run's output
```

The harness resolves the script relative to its own location, so it can be run
from the repository root or from inside `test/`.
