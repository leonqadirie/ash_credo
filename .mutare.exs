[
  paths: ["lib"],
  # The seeded build keeps test/support fixtures compiled at the project path,
  # so tests that compare a fixture's recorded file against the sandbox path
  # fail the baseline. A cold compile in the sandbox records sandbox paths.
  seed_app_build: false,
  workers: 4,
  timeout: 30_000,
  min_score: 80,
  # Uncovered mutants are left out of the score, so fail on them instead.
  max_no_coverage: 0
]
