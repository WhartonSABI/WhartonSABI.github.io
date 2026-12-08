#!/usr/bin/env Rscript

suppressPackageStartupMessages({
  library(readr)
  library(dplyr)
  library(stringr)
  library(jsonlite)
  library(nnet)
})

root <- getwd()
source_data_dir <- file.path(root, "..", "seminar", "projects", "rugby-ep", "data")
out_dir <- file.path(root, "public", "rugby-ep")
out_file <- file.path(out_dir, "data.json")

phase_file <- file.path(source_data_dir, "phase_2018-19.csv.gz")
kick_file <- file.path(source_data_dir, "Goal kicking data.csv.gz")
bootstrap_file <- file.path(source_data_dir, "bootstrap.rds")

zone_names <- c(
  "5m-Goal (opp)",
  "22m-5m (opp)",
  "10m-22m (opp)",
  "Half-10m (opp)",
  "10m-Half (own)",
  "22m-10m (own)",
  "5m-22m (own)",
  "Goal-5m (own)"
)

to_num <- function(x) {
  y <- suppressWarnings(as.numeric(x))
  ifelse(is.finite(y), y, NA_real_)
}

location_to_center <- c(
  "5m-Goal (opp)" = 5,
  "22m-5m (opp)" = 13.5,
  "10m-22m (opp)" = 31.0,
  "Half-10m (opp)" = 45.0,
  "10m-Half (own)" = 55.0,
  "22m-10m (own)" = 69.0,
  "5m-22m (own)" = 86.5,
  "Goal-5m (own)" = 97.5
)

phase_data <- read_csv(phase_file, show_col_types = FALSE) %>%
  mutate(
    outcome_points = str_extract(Outcome, "[-+]?\\d+") %>% to_num(),
    outcome_points = if_else(is.na(outcome_points), 0, outcome_points)
  )

# Team strengths
last_play <- phase_data %>%
  group_by(Round, Home, Away) %>%
  filter(ID == max(ID)) %>%
  ungroup() %>%
  mutate(
    score_change = outcome_points,
    final_points_difference = Points_Difference + score_change,
    final_diff_home = if_else(Team_In_Poss == "Home", final_points_difference, -final_points_difference)
  ) %>%
  select(Round, Home, Away, final_diff_home) %>%
  distinct()

team_results <- bind_rows(
  last_play %>%
    transmute(team = Home, win = if_else(final_diff_home > 0, 1, 0)),
  last_play %>%
    transmute(team = Away, win = if_else(final_diff_home < 0, 1, 0))
)

prior_games <- 2
team_strengths_df <- team_results %>%
  group_by(team) %>%
  summarise(
    wins = sum(win, na.rm = TRUE),
    games = n(),
    strength = (wins + 0.5 * prior_games) / (games + prior_games),
    .groups = "drop"
  ) %>%
  arrange(team)


# Kick model + restart lookup
kick_data <- read_csv(kick_file, show_col_types = FALSE) %>%
  filter(Type == 2) %>%
  transmute(
    x = to_num(`X1 Metres`),
    y = 100 - to_num(`Y1 Metres`),
    make = if_else(to_num(Quality) == 1, 1, 0)
  ) %>%
  filter(is.finite(x), is.finite(y), is.finite(make))

kick_data <- kick_data %>%
  mutate(
    angle = atan2(abs(x - 35), y) * (180 / pi),
    distance = sqrt((x - 35)^2 + y^2)
  )

kick_model <- glm(make ~ angle + distance, family = binomial(link = "logit"), data = kick_data)

phase_restarts <- phase_data %>%
  group_by(Round, Home, Away) %>%
  filter(Phase == 1) %>%
  mutate(
    points_diff_change = abs(Points_Difference) - abs(lag(Points_Difference)),
    is_first_row = row_number() == 1,
    is_second_half_start = Seconds_Remaining < 2400 & lag(Seconds_Remaining) >= 2400
  ) %>%
  filter(
    Play_Start == "Restart Kick",
    is.na(points_diff_change) | points_diff_change == 0,
    !is_first_row,
    !is.na(is_second_half_start) & !is_second_half_start
  ) %>%
  ungroup() %>%
  mutate(points = outcome_points)

# The restart smoother and shape-constrained lineout interpolation follow
# scripts/04_ep-kick.R and scripts/02_ep-lineout.R in the replication package.
meter_levels <- unname(location_to_center)
field_y <- 5:95
miss_curve <- function(rows) {
  zone <- aggregate(rows$points, list(location = rows$Location), mean)
  centers <- unname(location_to_center[zone$location])
  weights <- as.integer(table(factor(rows$Location, levels = zone$location)))
  if (length(centers) < 4L) {
    labels <- cut(field_y, c(0, 5, 22, 40, 50, 60, 78, 95, Inf), labels = zone_names)
    values <- zone$x[match(as.character(labels), zone$location)]
    values[is.na(values)] <- mean(rows$points)
    return(values)
  }
  fit <- smooth.spline(centers, zone$x, w = weights, spar = 0.6)
  predict(fit, pmax(min(centers), pmin(field_y, max(centers))))$y
}

lineout <- readRDS(bootstrap_file)
model <- lineout$point_estimate_model
# FMM derivatives are linear in the knot values. Export that fixed operator
# so the browser can apply R's Hyman slope limiter to any new team matchup.
slope_weights <- vapply(seq_along(meter_levels), function(i) {
  basis <- as.numeric(seq_along(meter_levels) == i)
  splinefun(meter_levels, basis, method = "fmm")(meter_levels, deriv = 1)
}, numeric(length(meter_levels)))

# These are independent resamplings of the three components, as in the
# project's joint bootstrap. The published marker below uses its original draws.
set.seed(20260504)
draw_ids <- sort(sample.int(length(lineout$bootstrap_coefficients), 600))
kick_design <- model.matrix(kick_model)
kick_draws <- lapply(draw_ids, function(i) {
  rows <- sample.int(nrow(kick_data), replace = TRUE)
  fit <- glm.fit(kick_design[rows, , drop = FALSE], kick_data$make[rows], family = binomial())
  restart_rows <- sample.int(nrow(phase_restarts), replace = TRUE)
  list(coef = unname(fit$coefficients), missEP = miss_curve(phase_restarts[restart_rows, ]))
})

decision <- readRDS(file.path(source_data_dir, "decision_bootstrap.rds"))
summarize_draws <- function(x) {
  list(mean = mean(x), lo = unname(quantile(x, .025)), hi = unname(quantile(x, .975)))
}
study <- lapply(seq_along(decision$d_touch), function(i) {
  d <- decision$delta_ep_boot[, i]
  list(gain = decision$d_touch[i],
       lineout = summarize_draws(decision$lineout_ep_boot[, i]),
       kick = summarize_draws(decision$kicking_boot$kick_ep),
       delta = summarize_draws(d), favorTouch = mean(d > 0))
})

payload <- list(
  teams = lapply(seq_len(nrow(team_strengths_df)), function(i) {
    list(name = team_strengths_df$team[i], strength = team_strengths_df$strength[i])
  }),
  study = list(x = decision$marker$x, y = decision$marker$y, gain = decision$marker_d_touch,
               draws = nrow(decision$delta_ep_boot), shifts = study),
  lineout = list(
    pointLevels = as.numeric(model$lev), coefNames = colnames(coef(model)),
    meterLevels = meter_levels, slopeWeights = slope_weights,
    coefBootstrap = lapply(draw_ids, function(i) unname(lineout$bootstrap_coefficients[[i]]))
  ),
  kick = list(minY = min(field_y), draws = kick_draws)
)
if (!dir.exists(out_dir)) dir.create(out_dir, recursive = TRUE)
writeLines(toJSON(payload, auto_unbox = TRUE, digits = 8), out_file, useBytes = TRUE)
message("Wrote ", out_file)
