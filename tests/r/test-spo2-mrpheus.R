# Parity between hypnos's own SpO2 code (analysis.R) and mrpheus::compute_spo2() and
# mrpheus::summarise_spo2(). hypnos keeps its own copy until the mrpheus release is on
# r-universe; this test stops the two drifting apart. It is skipped while the installed
# mrpheus does not have the functions. Delete it together with the copy in analysis.R, when
# hypnos calls mrpheus directly (see minions/logs/pending-wiring.md).

skip_if_not_installed("tibble")
skip_if_not_installed("mrpheus")
skip_if_not(
  all(c("compute_spo2", "summarise_spo2") %in% getNamespaceExports("mrpheus")),
  "the installed mrpheus has no compute_spo2()"
)

# `n` epochs of `spe` samples: mostly 95 +- 3, some epochs low, some with dropouts of every kind
random_spo2 <- function(n, spe, seed) {
  set.seed(seed)
  sig <- round(stats::rnorm(n * spe, 95, 3))
  low <- sample(n, n %/% 6)
  for (e in low) sig[((e - 1L) * spe + 1L):(e * spe)] <- sample(80:92, spe, replace = TRUE)
  share <- stats::runif(n)^2                                  # a different share of dropouts per epoch
  drop  <- stats::runif(n * spe) < rep(share, each = spe)
  kind  <- sample(c(0, NA, 101, 30), n * spe, replace = TRUE)
  sig[drop] <- kind[drop]
  sig
}

as_psg <- function(sig, spe, epoch_s = 30) {
  n <- length(sig) / spe
  structure(
    list(
      epochs      = lapply(seq_len(n), function(i) list(SpO2 = sig[((i - 1L) * spe + 1L):(i * spe)])),
      n_epochs    = n,
      epoch_s     = epoch_s,
      channel_map = tibble::tibble(label = "SpO2", type = "RESP", sample_rate = spe / epoch_s, bad = FALSE)
    ),
    class = "mrpheus_psg"
  )
}

for (spe in c(30L, 750L)) {
  for (range in list(c(50, 100), c(60, 97))) {
    test_that(sprintf("per-epoch statistics agree with mrpheus at %d samples an epoch, range %g to %g", spe, range[1], range[2]), {
      n    <- 120L
      sig  <- random_spo2(n, spe, seed = spe + range[1])
      mine <- c(list(channel = "SpO2", spe = spe), hy$.hypnos_spo2_epochs(sig, spe, n, range[1], range[2]))
      them <- mrpheus::compute_spo2(as_psg(sig, spe), "SpO2", range = range)

      expect_gt(sum(!them$valid), 5)                              # the data does exercise the dropout rule
      expect_equal(them$valid, mine$valid)
      expect_equal(them$n_valid, as.integer(mine$n))
      expect_equal(ifelse(them$n_valid > 0, them$mean * them$n_valid, 0), mine$sum)
      expect_equal(them$min, mine$min)
      expect_equal(them$max, mine$max)
      expect_equal(them$n_below, as.integer(mine$below))
    })

    test_that(sprintf("window summaries agree with mrpheus at %d samples an epoch, range %g to %g", spe, range[1], range[2]), {
      n    <- 120L
      sig  <- random_spo2(n, spe, seed = 100 + spe + range[1])
      mine <- c(list(channel = "SpO2", spe = spe), hy$.hypnos_spo2_epochs(sig, spe, n, range[1], range[2]))
      them <- mrpheus::compute_spo2(as_psg(sig, spe), "SpO2", range = range)

      set.seed(7)
      for (k in 1:40) {
        idx   <- sort(sample(n, 2))
        idx   <- idx[1]:idx[2]
        stage <- sample(c("W", "N1", "N2", "N3", "REM", NA), length(idx), replace = TRUE, prob = c(3, 1, 3, 1, 1, 1))
        a <- hy$.hypnos_spo2_summary(mine, stage, idx, 30)
        b <- mrpheus::summarise_spo2(them, stage, epochs = idx)
        expect_equal(b$spo2_mean, a$mean)
        expect_equal(b$spo2_min, a$min)
        expect_equal(b$spo2_max, a$max)
        expect_equal(b$t90_min, a$t90_min)
        expect_equal(b$invalid_min, a$invalid_min)
      }
    })
  }
}
