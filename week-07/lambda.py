import json, boto3

dynamodb = boto3.resource('dynamodb')
table = dynamodb.Table('Properties')


def lambda_handler(event, context):
    listing_id = event['pathParameters']['id']
    resp = table.get_item(Key={'L_ListingID': listing_id})
    # boto3 returns DynamoDB numbers as Decimal, which json.dumps can't encode
    return {
        'statusCode': 200,
        'body': json.dumps(resp.get('Item', {}), default=str)
    }