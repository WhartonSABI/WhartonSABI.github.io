// Keep the original Node entry point in sync with the project-data exporter.
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const generator = fileURLToPath(new URL('./generate-xg-plus-data.py', import.meta.url));
execFileSync('python3', [generator], { stdio: 'inherit' });
