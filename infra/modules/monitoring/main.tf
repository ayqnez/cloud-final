# CloudWatch alarms, dashboard, saved Logs Insights query and (outside
# Learner Lab) the monthly budget alert.

variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "alb_arn_suffix" {
  type = string
}

variable "tg_arn_suffix" {
  type = string
}

variable "cpu_instance_ids" {
  description = "Every VM whose CPU is alarmed: k3s nodes and DB servers."
  type        = map(string)
}

variable "db_node_names" {
  type = map(string)
}

variable "alert_cpu_pct" {
  type = number
}

variable "alert_5xx_per_min" {
  type = number
}

variable "alarm_email" {
  type = string
}

variable "create_budget" {
  type = bool
}

variable "monthly_budget_usd" {
  type = number
}

resource "aws_sns_topic" "alarms" {
  name              = "${var.prefix}-alarms"
  kms_master_key_id = "alias/aws/sns" # encrypted at rest (Trivy AVD-AWS-0095)
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alarm_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alarms.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

locals {
  actions = [aws_sns_topic.alarms.arn]
  lb_dims = { LoadBalancer = var.alb_arn_suffix }
  tg_dims = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.tg_arn_suffix }
}

# ---- Variant alarm 1: CPU above alert_cpu_pct, per VM ----
resource "aws_cloudwatch_metric_alarm" "cpu" {
  for_each            = var.cpu_instance_ids
  alarm_name          = "${var.prefix}-cpu-${each.key}"
  alarm_description   = "CPU above ${var.alert_cpu_pct}% for 10 minutes on ${each.key}"
  namespace           = "AWS/EC2"
  metric_name         = "CPUUtilization"
  dimensions          = { InstanceId = each.value }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  threshold           = var.alert_cpu_pct
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- Variant alarm 2: HTTP 5xx per minute (targets + ALB itself) ----
resource "aws_cloudwatch_metric_alarm" "http_5xx" {
  alarm_name          = "${var.prefix}-5xx-per-minute"
  alarm_description   = "More than ${var.alert_5xx_per_min} HTTP 5xx responses in one minute"
  evaluation_periods  = 1
  threshold           = var.alert_5xx_per_min
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions

  metric_query {
    id          = "total"
    expression  = "FILL(target, 0) + FILL(elb, 0)"
    label       = "5xx per minute"
    return_data = true
  }
  metric_query {
    id = "target"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_Target_5XX_Count"
      dimensions  = local.lb_dims
      period      = 60
      stat        = "Sum"
    }
  }
  metric_query {
    id = "elb"
    metric {
      namespace   = "AWS/ApplicationELB"
      metric_name = "HTTPCode_ELB_5XX_Count"
      dimensions  = local.lb_dims
      period      = 60
      stat        = "Sum"
    }
  }
}

# ---- Extra alarm 3: unhealthy targets ----
resource "aws_cloudwatch_metric_alarm" "unhealthy" {
  alarm_name          = "${var.prefix}-unhealthy-targets"
  alarm_description   = "At least one k3s node fails the /readyz health check"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.tg_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- Extra alarm 4: p95 latency ----
resource "aws_cloudwatch_metric_alarm" "latency_p95" {
  alarm_name          = "${var.prefix}-latency-p95"
  alarm_description   = "p95 target response time above 1 s for 5 minutes"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.lb_dims
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 5
  threshold           = 1
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- Extra alarm 5: replication lag (custom metric from the primary) ----
resource "aws_cloudwatch_metric_alarm" "replication_lag" {
  alarm_name          = "${var.prefix}-pg-replication-lag"
  alarm_description   = "Replica more than 60 s behind, or the metric stopped arriving"
  namespace           = "${var.prefix}/Postgres"
  metric_name         = "ReplicationLagSeconds"
  dimensions          = { Cluster = var.prefix }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 60
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

resource "aws_cloudwatch_metric_alarm" "no_replica" {
  alarm_name          = "${var.prefix}-pg-no-streaming-replica"
  alarm_description   = "The primary has no streaming replica"
  namespace           = "${var.prefix}/Postgres"
  metric_name         = "StreamingReplicas"
  dimensions          = { Cluster = var.prefix }
  statistic           = "Minimum"
  period              = 60
  evaluation_periods  = 3
  threshold           = 1
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = local.actions
  ok_actions          = local.actions
}

# ---- Extra alarm 6: DB data disk usage (CloudWatch agent) ----
resource "aws_cloudwatch_metric_alarm" "db_disk" {
  for_each            = { for k, id in var.cpu_instance_ids : k => id if startswith(k, "pg-") }
  alarm_name          = "${var.prefix}-disk-${each.key}"
  alarm_description   = "PostgreSQL data volume more than 80% full on ${each.key}"
  namespace           = "${var.prefix}/Hosts"
  metric_name         = "disk_used_percent"
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 80
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "missing"
  alarm_actions       = local.actions
  ok_actions          = local.actions
  dimensions = {
    InstanceId = each.value
    path       = "/var/lib/postgresql"
    device     = "nvme1n1"
    fstype     = "ext4"
  }
}

# ---- Dashboard ----
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "${var.prefix}-club-events"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 8, height = 6
        properties = {
          title = "ALB requests / 5xx per minute", region = var.region, stat = "Sum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix],
            [".", "HTTPCode_Target_5XX_Count", ".", "."],
            [".", "HTTPCode_ELB_5XX_Count", ".", "."],
          ]
          annotations = { horizontal = [{ label = "5xx alarm", value = var.alert_5xx_per_min }] }
        }
      },
      {
        type = "metric", x = 8, y = 0, width = 8, height = 6
        properties = {
          title = "Latency p50 / p95 / p99 (s)", region = var.region, period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, { stat = "p50" }],
            ["...", { stat = "p95" }],
            ["...", { stat = "p99" }],
          ]
        }
      },
      {
        type = "metric", x = 16, y = 0, width = 8, height = 6
        properties = {
          title = "Healthy / unhealthy targets", region = var.region, stat = "Maximum", period = 60
          metrics = [
            ["AWS/ApplicationELB", "HealthyHostCount", "TargetGroup", var.tg_arn_suffix, "LoadBalancer", var.alb_arn_suffix],
            [".", "UnHealthyHostCount", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title       = "CPU % per VM", region = var.region, stat = "Average", period = 300
          metrics     = [for k, id in var.cpu_instance_ids : ["AWS/EC2", "CPUUtilization", "InstanceId", id, { label = k }]]
          annotations = { horizontal = [{ label = "CPU alarm", value = var.alert_cpu_pct }] }
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title   = "Memory % per VM", region = var.region, stat = "Average", period = 60
          metrics = [for k, id in var.cpu_instance_ids : ["${var.prefix}/Hosts", "mem_used_percent", "InstanceId", id, { label = k }]]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 8, height = 6
        properties = {
          title = "PostgreSQL replication lag (s)", region = var.region, stat = "Maximum", period = 60
          metrics = [
            ["${var.prefix}/Postgres", "ReplicationLagSeconds", "Cluster", var.prefix],
            [".", "StreamingReplicas", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 8, y = 12, width = 8, height = 6
        properties = {
          title   = "PostgreSQL connections", region = var.region, stat = "Maximum", period = 60
          metrics = [for k, n in var.db_node_names : ["${var.prefix}/Postgres", "Connections", "Node", n, { label = k }]]
        }
      },
      {
        type = "log", x = 16, y = 12, width = 8, height = 6
        properties = {
          title  = "App errors (last hour)"
          region = var.region
          query  = "SOURCE '/${var.prefix}/app' | parse @message /(?<json>\\{.*\\})/ | filter json like /\"status\": 5/ | stats count(*) by bin(1m)"
        }
      },
      {
        type = "metric", x = 0, y = 18, width = 12, height = 6
        properties = {
          title = "Pods: ready / HPA replicas", region = var.region, stat = "Maximum", period = 60
          metrics = [
            ["${var.prefix}/Kubernetes", "ReadyPods", "Deployment", "club-events"],
            [".", "HpaReplicas", ".", "."],
          ]
          annotations = { horizontal = [{ label = "HPA max", value = 6 }, { label = "HPA min", value = 2 }] }
        }
      },
      {
        type = "metric", x = 12, y = 18, width = 12, height = 6
        properties = {
          title   = "Pod restarts (total)", region = var.region, stat = "Maximum", period = 60
          metrics = [["${var.prefix}/Kubernetes", "PodRestarts", "Deployment", "club-events"]]
        }
      },
    ]
  })
}

# ---- Saved query: follow one request_id through the logs ----
resource "aws_cloudwatch_query_definition" "request_id" {
  name            = "${var.prefix}/trace-request-id"
  log_group_names = ["/${var.prefix}/app", "/${var.prefix}/ingress"]
  query_string    = <<-EOT
    fields @timestamp, @logStream, @message
    | filter @message like /REPLACE_WITH_REQUEST_ID/
    | sort @timestamp asc
    | limit 100
  EOT
}

# ---- Budget (blocked in Learner Lab: the lab spend counter is used instead) ----
resource "aws_budgets_budget" "monthly" {
  count        = var.create_budget ? 1 : 0
  name         = "${var.prefix}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = [format("user:Project$%s", var.prefix)]
  }

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 80
    threshold_type            = "PERCENTAGE"
    notification_type         = "FORECASTED"
    subscriber_sns_topic_arns = [aws_sns_topic.alarms.arn]
  }

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.alarms.arn]
  }
}

output "sns_topic_arn" {
  value = aws_sns_topic.alarms.arn
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.main.dashboard_name
}
