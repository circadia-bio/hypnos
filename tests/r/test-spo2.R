# SpO2 summaries: per-epoch statistics, the dropout rules, the summary over staged sleep in a
# window, and the pipeline stage that reads the channel. Synthetic signals with numbers worked
# out by hand; needs no mrpheus.

skip_if_not_installed("tibble")
skip_if_not_installed("jsonlite")

# One value per epoch, at `spe` samples an epoch
by_epoch <- function(v, spe = 30) unlist(lapply(v, function(x) rep(x, spe)))

# A stored per-epoch result, as hypnos_spo2() leaves it
stored <- function(sig, spe = 30, n = length(sig) / spe, ...) {
  c(list(channel = "SpO2", spe = spe), hy$.hypnos_spo2_epochs(sig, spe, n, ...))
}

# ── Per-epoch statistics ──────────────────────────────────────────────────

test_that("a clean epoch is valid and its statistics are exact", {
  sig <- c(rep(96, 30), rep(c(88, 90, 92), 10), rep(97, 30))
  e <- hy$.hypnos_spo2_epochs(sig, 30, 3)
  expect_equal(e$valid, c(TRUE, TRUE, TRUE))
  expect_equal(e$n, c(30, 30, 30))
  expect_equal(e$sum, c(96 * 30, 2700, 97 * 30))
  expect_equal(e$min, c(96, 88, 97))
  expect_equal(e$max, c(96, 92, 97))
  expect_equal(e$below, c(0, 10, 0))                 # only the 88s: 90 itself is not below 90
})

test_that("90 is not below 90, and 89.9 is", {
  expect_equal(hy$.hypnos_spo2_epochs(rep(90, 30), 30, 1)$below, 0)
  expect_equal(hy$.hypnos_spo2_epochs(rep(89.9, 30), 30, 1)$below, 30)
})

test_that("zeros, values outside 50 to 100 and NA are dropouts and are left out", {
  sig <- c(rep(95, 18), rep(0, 6), rep(NA, 3), rep(101, 3))          # 18 of 30 samples are real
  e <- hy$.hypnos_spo2_epochs(sig, 30, 1)
  expect_true(e$valid)
  expect_equal(e$n, 18); expect_equal(e$sum, 18 * 95)
  expect_equal(c(e$min, e$max), c(95, 95))
  expect_equal(e$below, 0)                                           # the zeros are not time below 90
})

test_that("an epoch needs more than half of its samples: exactly half is not enough", {
  expect_true(hy$.hypnos_spo2_epochs(c(rep(95, 16), rep(0, 14)), 30, 1)$valid)
  expect_false(hy$.hypnos_spo2_epochs(c(rep(95, 15), rep(0, 15)), 30, 1)$valid)
  expect_false(hy$.hypnos_spo2_epochs(c(rep(95, 12), rep(0, 18)), 30, 1)$valid)
})

test_that("an epoch with no valid sample has no statistics, not zeros", {
  e <- hy$.hypnos_spo2_epochs(rep(0, 30), 30, 1)
  expect_false(e$valid)
  expect_true(is.na(e$min)); expect_true(is.na(e$max))
  expect_equal(e$n, 0); expect_equal(e$sum, 0)
})

test_that("a signal shorter than the epochs is padded with NA, so the missing part is a dropout", {
  sig <- c(rep(95, 30), rep(95, 15))                                 # epoch 2 has 15 of 30
  expect_equal(hy$.hypnos_spo2_epochs(sig, 30, 2)$valid, c(TRUE, FALSE))
  expect_equal(hy$.hypnos_spo2_epochs(c(sig, 95), 30, 2)$valid, c(TRUE, TRUE))   # 16 of 30
  expect_equal(hy$.hypnos_spo2_epochs(sig, 30, 3)$valid, c(TRUE, FALSE, FALSE))
})

test_that("a narrower valid range, as a header can give, turns more samples into dropouts", {
  sig <- c(rep(70, 10), rep(95, 10), rep(99, 10))
  expect_equal(hy$.hypnos_spo2_epochs(sig, 30, 1)$n, 30)
  e <- hy$.hypnos_spo2_epochs(sig, 30, 1, lo = 80, hi = 97)
  expect_equal(e$n, 10); expect_false(e$valid)
  expect_equal(hy$.hypnos_spo2_epochs(sig, 30, 1, lo = 80)$n, 20)
})

test_that("the same epoch gives the same answer at 1 Hz and at 25 Hz", {
  slow <- hy$.hypnos_spo2_epochs(c(rep(95, 20), rep(85, 10)), 30, 1)
  fast <- hy$.hypnos_spo2_epochs(c(rep(95, 500), rep(85, 250)), 750, 1)
  expect_equal(slow$sum / slow$n, fast$sum / fast$n)
  expect_equal(slow$below / 30, fast$below / 750)
  expect_equal(c(slow$min, slow$max), c(fast$min, fast$max))
})

# ── The summary over a window ─────────────────────────────────────────────

# Six epochs: 96 | 88 | no signal | 94 | 85 | 97, staged W N2 N2 REM W N3
sig6   <- by_epoch(c(96, 88, 0, 94, 85, 97))
stage6 <- c("W", "N2", "N2", "REM", "W", "N3")

test_that("only staged sleep with valid SpO2 counts: wake and dropout epochs are left out", {
  s <- hy$.hypnos_spo2_summary(stored(sig6), stage6, 1:6)
  expect_equal(s$channel, "SpO2")
  expect_equal(s$mean, (88 + 94 + 97) / 3)           # not the 96 and the 85 of the wake epochs
  expect_equal(s$min, 88); expect_equal(s$max, 97)
  expect_equal(s$t90_min, 0.5)                       # the 88 epoch, 30 samples of 1 s
  expect_equal(s$invalid_min, 0.5)                   # the asleep epoch without signal
})

test_that("a smaller window summarises only its own epochs", {
  s <- hy$.hypnos_spo2_summary(stored(sig6), stage6[4:6], 4:6)
  expect_equal(s$mean, 95.5); expect_equal(s$min, 94); expect_equal(s$max, 97)
  expect_equal(s$t90_min, 0)                         # valid data, none below 90: 0, not NA
  expect_equal(s$invalid_min, 0)
})

test_that("no valid SpO2 in staged sleep gives NA, and says how much sleep was left out", {
  s <- hy$.hypnos_spo2_summary(stored(sig6), c("W", "W"), c(1, 5))                 # wake only
  expect_true(all(is.na(c(s$mean, s$min, s$max, s$t90_min))))
  expect_equal(s$invalid_min, 0)
  s <- hy$.hypnos_spo2_summary(stored(sig6), c(NA, "N2"), 2:3)       # an unstaged epoch is not sleep
  expect_true(all(is.na(c(s$mean, s$min, s$max, s$t90_min))))
  expect_equal(s$invalid_min, 0.5)
})

test_that("time below 90 follows the sampling rate, not the number of samples", {
  sig <- c(rep(95, 500), rep(85, 250))               # one 30 s epoch at 25 Hz
  s <- hy$.hypnos_spo2_summary(stored(sig, spe = 750), "N2", 1L)
  expect_equal(s$t90_min, 250 * 30 / 750 / 60)       # 10 s
})

test_that("a file with no oximetry channel has no summary", {
  expect_null(hy$.hypnos_spo2_summary(NULL, stage6, 1:6))
})

# ── hypnos_spo2(): the pipeline stage ─────────────────────────────────────

spo2_psg <- function(sig, sr = 1, label = "SpO2", phys = c(0, 100)) {
  list(
    n_epochs    = floor(length(sig) / (sr * 30)),
    epoch_s     = 30,
    edf         = list(signals = stats::setNames(list(list(signal = sig)), label),
                       header  = list(sHeaders = data.frame(label = label, physicalMin = phys[1], physicalMax = phys[2]))),
    channel_map = data.frame(label = label, sample_rate = sr)
  )
}

test_that("no channel: nothing is stored, and the message says so", {
  hy$hypnos_reset(); st <- hy$.hypnos
  expect_match(hy$hypnos_spo2(NA_character_), "no oximetry channel")
  expect_null(st$spo2)
})

test_that("the stage stores the per-epoch statistics and reports the valid epochs", {
  st <- hy$.hypnos; hy$hypnos_reset()
  st$psg <- spo2_psg(sig6)
  msg <- hy$hypnos_spo2("SpO2")
  expect_match(msg, "5 of 6 epochs have valid SpO2")
  expect_match(msg, "valid range 50 to 100")
  expect_equal(st$spo2$channel, "SpO2"); expect_equal(st$spo2$spe, 30)
  expect_equal(st$spo2$valid, c(TRUE, TRUE, FALSE, TRUE, TRUE, TRUE))
})

test_that("the header's physical range narrows the valid range, and a missing range changes nothing", {
  st <- hy$.hypnos; hy$hypnos_reset()
  st$psg <- spo2_psg(sig6, phys = c(60, 96))
  expect_match(hy$hypnos_spo2("SpO2"), "valid range 60 to 96")
  expect_equal(st$spo2$valid, c(TRUE, TRUE, FALSE, TRUE, TRUE, FALSE))     # the 97 is outside the range
  st$psg <- spo2_psg(sig6, phys = c(NA, NA))
  expect_match(hy$hypnos_spo2("SpO2"), "valid range 50 to 100")
})

test_that("a channel sampled less than once per epoch is not used", {
  st <- hy$.hypnos; hy$hypnos_reset()
  st$psg <- spo2_psg(rep(95, 10), sr = 0.01)
  expect_match(hy$hypnos_spo2("SpO2"), "not used")
  expect_null(st$spo2)
})

test_that("a label that is not among the loaded signals is not used", {
  st <- hy$.hypnos; hy$hypnos_reset()
  st$psg <- spo2_psg(sig6)
  expect_match(hy$hypnos_spo2("SaO2"), "not used")
  expect_null(st$spo2)
})

test_that("running the stage again without a channel clears the earlier result", {
  st <- hy$.hypnos; hy$hypnos_reset()
  st$psg <- spo2_psg(sig6)
  hy$hypnos_spo2("SpO2")
  hy$hypnos_spo2(NA_character_)
  expect_null(st$spo2)
})

# ── In the markers JSON ───────────────────────────────────────────────────

# The state of the hypnos_metrics() tests in test-stages.R, window 3 to 18, with an SpO2 channel:
# 95 everywhere except epoch 1 (70), 4 (88), 6 (no signal), 10 (92) and 12 (80, awake).
spo2_metrics_state <- function(v = NULL) {
  hy$hypnos_reset(); st <- hy$.hypnos
  stage <- c("W", "W", "N1", "N2", "N2", "N3", NA, NA, "N2", "REM", "REM", "W", "N2", "W", "W", "REM", "N2", "W", "W", "W")
  st$psg     <- list(n_epochs = 20L, channel_map = tibble::tibble(label = "C4:A1", type = "EEG", sample_rate = 10, bad = FALSE))
  st$stages  <- tibble::tibble(epoch = 1:20, stage = stage)
  st$state   <- ifelse(is.na(stage), "flat", "ok")
  st$window  <- c(first = 3L, last = 18L)
  st$spec    <- NULL
  if (is.null(v)) { v <- rep(95, 20); v[c(1, 4, 6, 10, 12)] <- c(70, 88, 0, 92, 80) }
  st$spo2 <- stored(by_epoch(v), n = 20)
  invisible(st)
}
metrics_json <- function(...) jsonlite::fromJSON(hy$hypnos_metrics(...), simplifyVector = FALSE)

test_that("the markers JSON carries the SpO2 summary of the window, worked out by hand", {
  spo2_metrics_state()
  j <- metrics_json()
  # asleep in the window: epochs 3 4 5 6 9 10 11 13 16 17; epoch 6 has no signal
  expect_equal(j$spo2$channel, "SpO2")
  expect_equal(j$spo2$mean, (7 * 95 + 88 + 92) / 9, tolerance = 1e-3)
  expect_equal(j$spo2$min, 88); expect_equal(j$spo2$max, 95)
  expect_equal(j$spo2$t90_min, 0.5)
  expect_equal(j$spo2$invalid_min, 0.5)
  expect_null(j$metrics$spo2_mean)                     # kept apart from the sleep-architecture metrics
})

test_that("a window the user chose changes the SpO2 summary with it", {
  spo2_metrics_state()
  j <- metrics_json(first = 1L, last = 6L)             # W W N1 N2 N2 N3: asleep 3 to 6
  expect_equal(j$spo2$mean, (95 + 88 + 95) / 3, tolerance = 1e-3)
  expect_equal(j$spo2$min, 88); expect_equal(j$spo2$t90_min, 0.5); expect_equal(j$spo2$invalid_min, 0.5)
})

test_that("a file without an oximetry channel has no spo2 entry, and the other markers are as before", {
  spo2_metrics_state()
  hy$.hypnos$spo2 <- NULL
  j <- metrics_json()
  expect_null(j$spo2)
  expect_equal(j$metrics$tib_min, 8); expect_equal(j$metrics$tst_min, 5)
})

test_that("a channel with no valid SpO2 in staged sleep gives nulls and the minutes left out", {
  spo2_metrics_state(rep(0, 20))
  j <- metrics_json()
  expect_equal(j$spo2$channel, "SpO2")
  expect_null(j$spo2$mean); expect_null(j$spo2$min); expect_null(j$spo2$max); expect_null(j$spo2$t90_min)
  expect_equal(j$spo2$invalid_min, 5)                  # 10 epochs asleep, all without valid SpO2
})
