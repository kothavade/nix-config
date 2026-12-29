# Turns `comin status --json` (null if comin did not answer) into a report.
def git: .source.git;
def commit: git.selected_commit_id;
def error: if . == null or . == "" then null else .[-1500:] end;

.builder.generation as $built
| .deployer.deployment as $deployed
| .fetcher.git_repository_status as $repo
# comin does not redeploy a commit that builds the same system, so look at the newer build first.
| (first(($built, $deployed.generation) | select(. != null and .out_path == $system)) // null) as $running
| {
    host: $host,
    result: (
      if . == null then "comin not answering"
      elif .is_suspended then "suspended"
      elif .builder.is_evaluating then "evaluating"
      elif .builder.is_building then "building"
      elif .deployer.is_deploying then "switching"
      elif $built.eval_status == "failed" then "evaluation failed"
      elif $built.build_status == "failed" then "build failed"
      elif $deployed.status == "failed" and ($built == null or $deployed.generation.uuid == $built.uuid) then "switch failed"
      elif $running == null or ($running | commit) != $repo.selected_commit_id then "not on the latest commit"
      else "ok" end
    ),
    running_commit: ($running | if . then commit else null end),
    running_branch: ($running | if . then git.selected_branch_name else null end),
    latest_commit: $repo.selected_commit_id,
    latest_branch: $repo.selected_branch_name,
    attempted_commit: ($built | if . then commit else null end),
    switched_at: $deployed.ended_at,
    error: (($built.eval_err | error) // ($built.build_err | error) // ($deployed.error_msg | error)),
    fetch_error: ([$repo.remotes[]?.fetch_error_msg | error | values] | first),
    needs_reboot: .need_to_reboot,
    system: $system,
    services: $services,
    failed_units: ($failed_units | split("\n") | map(select(. != "")))
  }
# An earlier deployment's error says nothing about a commit that needed no switch.
| if .result == "ok" then .error = null else . end
