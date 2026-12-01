# Latest stack version available in the region (used when var.stack_version is empty)
data "ec_stack" "latest" {
  version_regex = "latest"
  region        = var.region
}

locals {
  version = var.stack_version != "" ? var.stack_version : data.ec_stack.latest.version
}

resource "ec_deployment" "demo" {
  name                   = var.deployment_name
  region                 = var.region
  version                = local.version
  deployment_template_id = var.deployment_template_id
  tags                   = var.tags

  elasticsearch = {
    hot = {
      autoscaling = {
        # fixed size: the demo does not need autoscaling
        size       = var.es_hot_size
        zone_count = var.es_zone_count
      }
    }
    ml = var.ml_enabled ? {
      autoscaling = {
        autoscale  = false
        size       = "1g"
        zone_count = 1
      }
    } : null
  }

  kibana = {
    size       = "2g"
    zone_count = 1
  }

  # Needed for Fleet / Elastic Agent / APM (O11y demo) and the managed OTLP endpoint
  integrations_server = {
    size       = "1g"
    zone_count = 1
  }
}
