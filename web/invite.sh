#!/bin/sh
# A link that works once, within 7 days: AWS_PROFILE=... web/invite.sh tracking.example.com [name]
# Without a name it makes a new account. With one, it sets a new password for that account.
set -eu
export AWS_REGION="${AWS_REGION:-eu-west-1}" AWS_PAGER=""
WORD=$(openssl rand -hex 20)
PK="invite#$(printf %s "$WORD" | openssl dgst -sha256 -binary | openssl base64 | tr '+/' '-_' | tr -d '=\n')"
TABLE=$(aws cloudformation describe-stacks --stack-name body-scan --query "Stacks[0].Outputs[?OutputKey=='Table'].OutputValue" --output text)
NAME=${2:+",\"name\":{\"S\":\"$2\"}"}
aws dynamodb put-item --table-name "$TABLE" --item "{\"pk\":{\"S\":\"$PK\"},\"ttl\":{\"N\":\"$(($(date +%s) + 604800))\"}$NAME}"
echo "https://$1/#invite=$WORD"
