'use strict';

console.error('Orbit: publicacao bloqueada; configuracao exclusiva do Firebase Emulator.');
// Windows cross-spawn can misreport exit 1 from a shell hook as ENOENT.
process.exitCode = 78;
