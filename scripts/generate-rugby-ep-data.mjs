// Keep the original Node entry point on the same data schema as the live app.
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
execFileSync('Rscript', ['scripts/generate-rugby-ep-data.R'], { cwd: root, stdio: 'inherit' });
