#!/usr/bin/env Rscript
# Rebuild the explorer from the public paper's released evaluation, without refitting.
suppressPackageStartupMessages({library(arrow); library(data.table); library(jsonlite)})
project <- normalizePath(Sys.getenv("ABS_PROJECT_DIR", "../seminar/projects/abs"))
results <- file.path(project, "results")
inputs <- file.path(project, "data", "analysis")
sample <- fread(file.path(inputs, "sample_summary.csv"))
split <- fread(file.path(inputs, "split_games.csv"), colClasses = c(game_pk = "character"))
evaluation <- split[partition == "confirmation", game_pk]

actions <- as.data.table(read_parquet(file.path(results, "policy_actions.parquet"),
  col_select = c("game_pk", "pitch_order", "stake_G")))
ledger <- as.data.table(read_parquet(file.path(inputs, "pitch_ledger.parquet"),
  col_select = c("game_pk", "pitch_order", "abs_eligible", "game_date", "inning", "adverse_role",
    "home_team", "home_team_id", "away_team", "adverse_team_id", "challenge_occurred",
    "challenger_player_id", "challenger_name", "challenger_role", "is_overturned",
    "correctable_opportunity", "opportunity_status", "balls_before", "strikes_before",
    "outs_before", "bat_score", "fld_score", "on_1b", "on_2b", "on_3b", "plate_x",
    "plate_z", "sz_top", "sz_bot")))
ledger[, game_pk := as.character(game_pk)]
actions[, game_pk := as.character(game_pk)]
ledger <- ledger[game_pk %in% evaluation & abs_eligible == TRUE]
keys <- c("game_pk", "pitch_order")
stopifnot(!anyDuplicated(ledger, by = keys), !anyDuplicated(actions, by = keys),
          fsetequal(ledger[, ..keys], actions[, ..keys]))
pitches <- merge(ledger, actions, by = keys)
pitches[, team := fifelse(adverse_team_id == home_team_id, home_team, away_team)]
pitches[, recoveredRe := fifelse(is_overturned %in% TRUE, stake_G, 0)]

# Actual decisions and outcomes, and the run value of an overturn from the selected RE model.
attempts <- pitches[challenge_occurred == TRUE]
by_team <- pitches[, .(
  games = uniqueN(game_pk), attempts = sum(challenge_occurred),
  successRate = sum(is_overturned %in% TRUE) / sum(challenge_occurred),
  recoveredRe = sum(recoveredRe),
  missedRe = sum(stake_G[opportunity_status == "missed_available"]),
  outRe = sum(stake_G[opportunity_status == "out_of_challenges"])
), by = team][order(team)]
by_team[, totalForgoneRe := missedRe + outRe]
by_player <- attempts[, .(name = challenger_name[1L], team = paste(sort(unique(team)), collapse = " / "),
  attempts = .N, successRate = mean(is_overturned), recoveredRe = sum(recoveredRe)),
  by = .(id = challenger_player_id, role = challenger_role)][order(-attempts, name)]
by_role <- attempts[, .(attempts = .N, successRate = mean(is_overturned),
  recoveredRe = sum(recoveredRe)), by = .(role = challenger_role)][order(-attempts)]

correctable <- pitches[correctable_opportunity == TRUE]
correctable[, type := fcase(opportunity_status == "challenged", "challenged",
  opportunity_status == "missed_available", "missed",
  opportunity_status == "out_of_challenges", "out")]
stopifnot(!anyNA(correctable$type))
total <- correctable[, .(opportunities = .N, re = sum(stake_G)), by = type]
group_values <- function(keys) {
  correctable[, .(opportunities = .N, re = sum(stake_G)), by = c(keys, "type")]
}

correctable[, inningGroup := fifelse(inning >= 10, "10+", as.character(inning))]
correctable[, margin := fifelse(adverse_role == "offense", bat_score - fld_score, fld_score - bat_score)]
correctable[, score := fcase(margin <= -3, "Down 3+", margin == -2, "Down 2",
  margin == -1, "Down 1", margin == 0, "Tied", margin == 1, "Up 1", margin == 2, "Up 2",
  margin >= 3, "Up 3+")]
correctable[, bases := fcase(!is.na(on_1b) & !is.na(on_2b) & !is.na(on_3b), "Bases loaded",
  !is.na(on_2b) | !is.na(on_3b), "RISP", !is.na(on_1b), "First only", default = "Empty")]
categories <- function(key, levels) {
  values <- setnames(group_values(key), key, "situation")
  values[, order := match(situation, levels)]
  values
}

x_edges <- seq(-1.35, 1.35, length.out = 14)
z_edges <- seq(-0.35, 1.35, length.out = 14)
zone <- correctable[type %in% c("missed", "out") & sz_top > sz_bot, .N, by = .(type,
  xb = cut(plate_x, x_edges, labels = FALSE, include.lowest = TRUE),
  zb = cut((plate_z - sz_bot) / (sz_top - sz_bot), z_edges, labels = FALSE, include.lowest = TRUE))]
zone <- zone[!is.na(xb) & !is.na(zb), .(type, opportunities = N,
  x = (x_edges[xb] + x_edges[xb+1]) / 2, z = (z_edges[zb] + z_edges[zb+1]) / 2,
  width = diff(x_edges)[1], height = diff(z_edges)[1])]

meta <- list(games = uniqueN(pitches$game_pk), eligible = nrow(pitches),
  development = sample[partition == "development", games], end = max(pitches$game_date),
  start = min(pitches$game_date), correctable = nrow(correctable), officialAttempts = nrow(attempts),
  overturns = sum(attempts$is_overturned), actualGrossRe = sum(attempts$recoveredRe),
  challengedCorrectable = total[type == "challenged", opportunities],
  missedCount = total[type == "missed", opportunities], outCount = total[type == "out", opportunities],
  missedRe = total[type == "missed", re], outRe = total[type == "out", re])
meta$availableOpportunityChallengeRate <- with(meta, challengedCorrectable / (challengedCorrectable + missedCount))
summaries <- fread(file.path(results, "summary.csv"))
observed <- summaries[policy == "observed" & role == "combined"]
oracle <- summaries[policy == "oracle" & role == "combined"]
stopifnot(meta$games == observed$games, meta$officialAttempts == observed$attempts,
  meta$overturns == observed$successes, abs(meta$actualGrossRe - observed$captured_re) < 1e-6,
  abs(sum(pmax(correctable$stake_G, 0)) - oracle$captured_re) < 1e-6, sum(by_player$attempts) == meta$officialAttempts)

illustrations <- file.path(results, "illustrations")
policy <- list(comparison = fread(file.path(illustrations, "recovered_value_table.csv")),
  metrics = summaries[policy %in% c("bellman_optimal", "observed") & role == "combined",
    .(policy, attempts_per_game, success_rate, runs_per_overturn = captured_re / successes)],
  inventory = fread(file.path(illustrations, "inventory_values.csv")),
  cases = fread(file.path(illustrations, "case_values.csv"))[, .(player, count_state, gain_re,
    posterior_threshold, conditional_action_probability)])
payload <- list(meta = meta, policy = policy, teams = by_team, players = by_player, playerRoles = by_role,
  situations = list(count = setnames(group_values(c("balls_before", "strikes_before")),
    c("balls_before", "strikes_before"), c("balls", "strikes")),
    inning = setnames(group_values("inningGroup"), "inningGroup", "inning"),
    side = setnames(group_values("adverse_role"), "adverse_role", "side"),
    outs = setnames(group_values("outs_before"), "outs_before", "outs"),
    score = categories("score", c("Down 3+", "Down 2", "Down 1", "Tied", "Up 1", "Up 2", "Up 3+")),
    bases = categories("bases", c("Empty", "First only", "RISP", "Bases loaded")), zone = zone))
out <- "public/abs/data.json"
tmp <- tempfile(tmpdir = dirname(out))
write_json(payload, tmp, auto_unbox = TRUE, digits = 9, na = "null")
stopifnot(file.rename(tmp, out))
