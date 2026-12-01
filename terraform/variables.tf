variable "deployment_name" {
  description = "Name of the Elastic Cloud deployment"
  type        = string
  default     = "workflow-demo"
}

variable "region" {
  description = "Cloud region ID, e.g. gcp-europe-west1, aws-eu-west-1, azure-westeurope"
  type        = string
  default     = "gcp-europe-west1"
}

variable "stack_version" {
  description = "Stack version. Empty = latest available in the region (Workflows and Agent Builder need a recent 9.x)."
  type        = string
  default     = ""
}

variable "deployment_template_id" {
  description = "Hardware profile, must match the region's cloud provider (gcp-storage-optimized, aws-storage-optimized, azure-storage-optimized...)"
  type        = string
  default     = "gcp-storage-optimized"
}

variable "es_hot_size" {
  description = "Hot tier size per zone"
  type        = string
  default     = "4g"
}

variable "es_zone_count" {
  type    = number
  default = 1
}

variable "ml_enabled" {
  description = "Add a machine learning node (needed for the O11y/Security ML demos and for local inference)"
  type        = bool
  default     = true
}

variable "tags" {
  type    = map(string)
  default = { project = "workflow-demo", owner = "demo" }
}
