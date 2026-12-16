[
  {
    uid = "security-archive-collector";
    title = "Security archive collection is unavailable";
    severity = "critical";
    hold = "2m";
    expr = "absent(security_log_archive_collector_timestamp_seconds) or time() - security_log_archive_collector_timestamp_seconds > 90";
    description = "Inspect the collector and the spool. Do not delete pending segments or reset its journal cursor.";
  }
  {
    uid = "security-archive-delivery";
    title = "Security archive delivery exceeds five minutes";
    severity = "warning";
    hold = "2m";
    expr = "time() - security_log_archive_uploaded_watermark_seconds > 300 or security_log_archive_oldest_pending_age_seconds > 300";
    description = "Inspect upload failures, rsync.net connectivity and pending age. A fresh upload does not imply that older backlog has cleared.";
  }
  {
    uid = "security-archive-capacity";
    title = "Security archive buffer exceeds 80 percent";
    severity = "warning";
    hold = "5m";
    expr = "security_log_archive_buffer_bytes / security_log_archive_buffer_limit_bytes > 0.8";
    description = "Restore delivery before the archive pauses. Retain all unacknowledged records.";
  }
  {
    uid = "security-archive-paused";
    title = "Security archive collection is paused or near capacity";
    severity = "critical";
    hold = "0s";
    expr = "security_log_archive_paused > 0 or security_log_archive_buffer_bytes / security_log_archive_buffer_limit_bytes > 0.9";
    description = "Collection preserves unsent evidence at its buffer or filesystem limit. Restore delivery and inspect available journal history before resuming.";
  }
  {
    uid = "security-archive-loss";
    title = "Security archive detected an evidence gap or upstream loss";
    severity = "critical";
    hold = "0s";
    expr = "time() - security_log_archive_loss_timestamp_seconds < 600";
    description = "Record the affected interval and inspect gap records or CrowdSec loss reports. An uploader cannot recover records lost before journaling.";
  }
  {
    uid = "security-archive-schema";
    title = "Security archive encountered unsupported records";
    severity = "warning";
    hold = "0s";
    expr = "increase(security_log_archive_unparsed_total[10m]) > 0";
    description = "Metadata-only records were retained. Review the installed producer schema before adding allowlisted fields; never enable raw message passthrough.";
  }
  {
    uid = "security-archive-search";
    title = "Service access search delivery exceeds five minutes";
    severity = "warning";
    hold = "2m";
    expr = "(time() - security_log_archive_search_watermark_seconds > 300 or security_log_archive_search_oldest_pending_age_seconds > 300) and on() (security_log_archive_search_enabled == 1)";
    description = "Inspect security-log-archive-search and service-access-logs. Failed read-back, disk checkpoint or checkpoint cleanup retains pending segments. Preserve the queue; independently archived records remain recoverable.";
  }
  {
    uid = "security-archive-search-capacity";
    title = "Service access history is near its disk limit";
    severity = "warning";
    hold = "5m";
    expr = "sum(vl_data_size_bytes{job=\"service-access-logs\"}) / max(vl_max_disk_space_usage_bytes{job=\"service-access-logs\"}) > 0.8 or max(vl_storage_is_read_only{job=\"service-access-logs\"}) > 0";
    description = "Re-measure annual request volume and available capacity before the database expires history to fit its disk cap. Compare the oldest local record with the agreed retention; preserve the independent archive.";
  }
  {
    uid = "security-archive-host-status";
    title = "Host audit status is missing or incomplete";
    severity = "critical";
    hold = "2m";
    expr = "(time() - security_log_archive_host_status_timestamp > 180 or security_log_archive_host_status_status_complete == 0 or security_log_archive_host_status_kernel_enabled != 1 or security_log_archive_host_status_active_plugins < 1 or time() - security_log_archive_host_watches_timestamp > 180 or security_log_archive_host_watches_status_complete == 0 or security_log_archive_host_watches_failed > 0) and on(instance, job) (security_log_archive_host_audit_enabled == 1)";
    description = "Inspect host-access-audit-status, host-access-audit-watches and auditd. Missing numeric status is not zero loss. Preserve the spool and raw local evidence.";
  }
  {
    uid = "security-archive-host-loss";
    title = "Host audit reports kernel or dispatcher loss";
    severity = "critical";
    hold = "0s";
    expr = "(security_log_archive_host_status_kernel_lost > 0 or security_log_archive_host_status_dispatcher_overflow > 0 or security_log_archive_host_status_dispatcher_suspended > 0) and on(instance, job) (security_log_archive_host_audit_enabled == 1)";
    description = "Record the boot and affected interval, restore audit delivery and verify a marked harmless event through search and independent recovery. Do not reset counters to clear the alert.";
  }
]
