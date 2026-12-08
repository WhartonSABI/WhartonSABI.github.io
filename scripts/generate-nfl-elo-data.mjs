import fs from 'node:fs';
import path from 'node:path';

const revisionRoot = path.resolve(process.env.NFL_ELO_REVISION_DIR ?? '../lab/projects/nfl-elo/data/revision');
const intervalsFile = path.join(revisionRoot, 'retrieval/weekly-reporting-cohorts-run11-v3-20261005/results/reporting_cohort_weekly_intervals.csv');
const validationFile = path.join(revisionRoot, 'runs/revision-20261007-12-tuned-baseline-validation/results/validation_summary.csv');
const outputFile = path.resolve('public/nfl-elo/data.json');

function parseCSV(text) {
  const lines = text.trim().split(/\r?\n/);
  if (lines.length < 2) return [];
  const headers = parseLine(lines[0]);
  return lines.slice(1).map((line) => {
    const cols = parseLine(line);
    const row = {};
    headers.forEach((h, i) => {
      row[h] = cols[i] ?? '';
    });
    return row;
  });
}

function parseLine(line) {
  const out = [];
  let cur = '';
  let inQuotes = false;

  for (let i = 0; i < line.length; i += 1) {
    const ch = line[i];
    if (ch === '"') {
      if (inQuotes && line[i + 1] === '"') {
        cur += '"';
        i += 1;
      } else {
        inQuotes = !inQuotes;
      }
      continue;
    }
    if (ch === ',' && !inQuotes) {
      out.push(cur);
      cur = '';
      continue;
    }
    cur += ch;
  }

  out.push(cur);
  return out;
}

function numeric(value, field) {
  if (value === undefined || value.trim() === '' || !Number.isFinite(Number(value))) {
    throw new Error(`Invalid ${field}: ${value}`);
  }
  return Number(value);
}

const models = Object.fromEntries(['win', 'severity'].map((key) => [key, {
  roles: { Rusher: { players: [] }, Blocker: { players: [] } },
}]));
const players = new Map();
for (const row of parseCSV(fs.readFileSync(intervalsFile, 'utf8'))) {
  if (row.observed_eligible === 'FALSE') continue; // The source leaves pre-debut estimates undefined.
  const { model, role, player_name: name } = row;
  const key = [model, role, row.player_key].join('|');
  if (!players.has(key)) {
    const player = {
      name,
      seasonRank: numeric(row.season_end_rank, 'season rank'),
      matchups: numeric(row.fullseason_interactions, 'full-season matchups'),
      series: [],
    };
    models[model].roles[role].players.push(player);
    players.set(key, player);
  }
  const point = {
    week: numeric(row.week, 'week'),
    score: numeric(row.point, 'rating'),
    matchups: numeric(row.role_interactions, 'cumulative matchups'),
  };
  if (row.interval_status === 'complete') {
    if (Number(row.n_boot) !== 1000) throw new Error(`Unexpected bootstrap count for ${key}`);
    point.lower = numeric(row.lower, 'lower bound');
    point.upper = numeric(row.upper, 'upper bound');
  }
  players.get(key).series.push(point);
}

for (const model of Object.values(models)) {
  for (const group of Object.values(model.roles)) {
    group.players.sort((a, b) => a.seasonRank - b.seasonRank);
    for (const player of group.players) player.series.sort((a, b) => a.week - b.week);
  }
}

for (const row of parseCSV(fs.readFileSync(validationFile, 'utf8'))) {
  if (row.baseline !== 'training_cv_selected') continue;
  models[row.model].validation = {
    reduction: numeric(row.percent_improvement, 'log loss reduction'),
    lower: numeric(row.percent_improvement_q025, 'lower reduction bound'),
    upper: numeric(row.percent_improvement_q975, 'upper reduction bound'),
    games: numeric(row.test_games, 'held-out games'),
  };
}
for (const model of Object.values(models)) {
  if (!model.validation) throw new Error('Missing tuned historical comparison');
}

fs.mkdirSync(path.dirname(outputFile), { recursive: true });
fs.writeFileSync(outputFile, `${JSON.stringify({ season: 2021, models })}\n`);
console.log(`Wrote ${outputFile}`);
