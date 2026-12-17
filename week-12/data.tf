# Week 4's Properties table no longer exists in the account (checked with
# `aws dynamodb list-tables` before the first apply), so it is created here
# rather than imported.
resource "aws_dynamodb_table" "properties" {
  name         = "Properties"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "L_ListingID"

  attribute {
    name = "L_ListingID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled = true # AWS-managed KMS key
  }

  # Left off so the capstone can be torn down with `terraform destroy`.
  # In a long-lived prod account this should be true.
  deletion_protection_enabled = false
}

locals {
  seed_rows    = csvdecode(file("${path.module}/../propertylite/rets_property_sample.csv"))
  numeric_cols = ["L_Keyword2", "LM_Dec_3", "LM_Int2_3", "L_SystemPrice"]
}

# Seed data straight from the CSV the app used to read. Numeric columns are
# stored as DynamoDB numbers (they come back to Python as Decimal).
resource "aws_dynamodb_table_item" "seed" {
  for_each = { for row in local.seed_rows : row.L_ListingID => row }

  table_name = aws_dynamodb_table.properties.name
  hash_key   = aws_dynamodb_table.properties.hash_key

  item = jsonencode({
    # tostring(tonumber()) normalises "2.0" -> "2" the way DynamoDB stores it;
    # without it every plan shows a perpetual diff on these items.
    for k, v in each.value : k => (contains(local.numeric_cols, k) ? { N = tostring(tonumber(v)) } : { S = v }) if v != ""
  })
}
