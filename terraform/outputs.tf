output "deployment_id" {
  value = ec_deployment.demo.id
}

output "es_url" {
  value = ec_deployment.demo.elasticsearch.https_endpoint
}

output "kibana_url" {
  value = ec_deployment.demo.kibana.https_endpoint
}

output "elastic_username" {
  value = ec_deployment.demo.elasticsearch_username
}

output "elastic_password" {
  value     = ec_deployment.demo.elasticsearch_password
  sensitive = true
}

# The provider's https_endpoint uses the deployment ID; the alias is what builds the direct endpoints
output "alias" {
  value = ec_deployment.demo.alias
}
