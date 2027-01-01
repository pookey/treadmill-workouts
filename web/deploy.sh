#!/bin/sh
# Puts the body scan page on AWS, or updates it: AWS_PROFILE=... web/deploy.sh tracking.example.com
# DNS is kept elsewhere, so the first run stops after asking for the certificate and prints the record it needs.
# Once the certificate is issued, run it again; it ends with the address to point the name at.
set -eu
DOMAIN=$1 STACK=body-scan
export AWS_REGION="${AWS_REGION:-eu-west-1}" AWS_PAGER=""
cd "$(dirname "$0")"

CERT=$(aws acm list-certificates --region us-east-1 --certificate-statuses ISSUED PENDING_VALIDATION \
  --query "CertificateSummaryList[?DomainName=='$DOMAIN'].CertificateArn | [0]" --output text)
if [ "$CERT" = None ]; then
  CERT=$(aws acm request-certificate --region us-east-1 --domain-name "$DOMAIN" --validation-method DNS --query CertificateArn --output text)
  sleep 10
fi
if [ "$(aws acm describe-certificate --region us-east-1 --certificate-arn "$CERT" --query Certificate.Status --output text)" != ISSUED ]; then
  echo "Add this DNS record (not proxied), wait for the certificate, then run this again:"
  aws acm describe-certificate --region us-east-1 --certificate-arn "$CERT" --query 'Certificate.DomainValidationOptions[0].ResourceRecord' --output table
  exit 0
fi

./fetch-vendor.sh
aws cloudformation deploy --stack-name $STACK --template-file server/template.yaml --capabilities CAPABILITY_IAM \
  --no-fail-on-empty-changeset --parameter-overrides "Domain=$DOMAIN" "CertificateArn=$CERT"
out() { aws cloudformation describe-stacks --stack-name $STACK --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }

zip=$(mktemp -d)/code.zip
(cd server && zip -q "$zip" index.mjs api.mjs)
aws lambda update-function-code --function-name "$(out Function)" --zip-file "fileb://$zip" --query LastModified --output text
rm "$zip"

B=$(out SiteBucket)
# The models never change under the same name without a new version in the service worker. Everything else is checked each time.
aws s3 sync site/vendor "s3://$B/vendor" --delete --size-only --cache-control "public, max-age=2592000" --exclude '*.mjs' --exclude '*.wasm'
aws s3 cp site/vendor "s3://$B/vendor" --recursive --exclude '*' --include '*.mjs' --content-type text/javascript --cache-control "public, max-age=2592000"
aws s3 cp site/vendor "s3://$B/vendor" --recursive --exclude '*' --include '*.wasm' --content-type application/wasm --cache-control "public, max-age=2592000"
aws s3 sync site "s3://$B" --delete --exclude 'vendor/*' --exclude '*.webmanifest' --cache-control no-cache
aws s3 cp site/manifest.webmanifest "s3://$B/" --content-type application/manifest+json --cache-control no-cache
aws cloudfront create-invalidation --distribution-id "$(out DistributionId)" --paths '/*' --query Invalidation.Status --output text
echo "Point $DOMAIN at $(out Address) (CNAME, not proxied)."
