// On AWS: an API Gateway request in, DynamoDB for accounts, S3 (locked with a key of its own) for the check-ins and photos.
import { DynamoDBClient } from '@aws-sdk/client-dynamodb';
import { DynamoDBDocumentClient, DeleteCommand, GetCommand, PutCommand, UpdateCommand } from '@aws-sdk/lib-dynamodb';
import { DeleteObjectCommand, DeleteObjectsCommand, GetObjectCommand, ListObjectVersionsCommand, ListObjectsV2Command, PutObjectCommand, S3Client } from '@aws-sdk/client-s3';
import { api } from './api.mjs';

const { TABLE, BUCKET } = process.env;
const dynamo = DynamoDBDocumentClient.from(new DynamoDBClient()), s3 = new S3Client();
const unless = name => e => { if (e.name === name) return null; throw e; };

const db = {
  get: async pk => (await dynamo.send(new GetCommand({ TableName: TABLE, Key: { pk }, ConsistentRead: true }))).Item,
  put: async (Item, { ifNew } = {}) => !!await dynamo.send(new PutCommand({ TableName: TABLE, Item, ...(ifNew && { ConditionExpression: 'attribute_not_exists(pk)' }) })).catch(unless('ConditionalCheckFailedException')),
  take: async pk => (await dynamo.send(new DeleteCommand({ TableName: TABLE, Key: { pk }, ReturnValues: 'ALL_OLD' }))).Attributes,
  delete: pk => dynamo.send(new DeleteCommand({ TableName: TABLE, Key: { pk } })),
  /// Counts within a stretch of time. DynamoDB clears old items late, so one that has run out starts again here.
  async add(pk, field, ttl, now) {
    const names = { '#n': field, '#t': 'ttl' };
    const more = await dynamo.send(new UpdateCommand({ TableName: TABLE, Key: { pk }, UpdateExpression: 'ADD #n :one', ConditionExpression: '#t > :now',
      ExpressionAttributeNames: names, ExpressionAttributeValues: { ':one': 1, ':now': now }, ReturnValues: 'ALL_NEW' })).catch(unless('ConditionalCheckFailedException'));
    if (more) return more.Attributes[field];
    await dynamo.send(new PutCommand({ TableName: TABLE, Item: { pk, [field]: 1, ttl } }));
    return 1;
  },
};

const files = {
  async list(Prefix) {
    const out = [];
    let ContinuationToken;
    do {
      const r = await s3.send(new ListObjectsV2Command({ Bucket: BUCKET, Prefix, ContinuationToken }));
      for (const o of r.Contents || []) out.push({ key: o.Key, tag: o.ETag });
      ContinuationToken = r.NextContinuationToken;
    } while (ContinuationToken);
    return out;
  },
  async get(Key) {
    const r = await s3.send(new GetObjectCommand({ Bucket: BUCKET, Key })).catch(unless('NoSuchKey'));
    return r && Buffer.from(await r.Body.transformToByteArray());
  },
  put: async (Key, Body) => (await s3.send(new PutObjectCommand({ Bucket: BUCKET, Key, Body, ContentType: 'application/octet-stream' }))).ETag,
  delete: Key => s3.send(new DeleteObjectCommand({ Bucket: BUCKET, Key })),
  /// Everything, older versions too.
  async clear(Prefix) {
    for (;;) {
      const r = await s3.send(new ListObjectVersionsCommand({ Bucket: BUCKET, Prefix }));
      const Objects = [...(r.Versions || []), ...(r.DeleteMarkers || [])].map(({ Key, VersionId }) => ({ Key, VersionId }));
      if (!Objects.length) return;
      const d = await s3.send(new DeleteObjectsCommand({ Bucket: BUCKET, Delete: { Objects, Quiet: true } }));
      if (d.Errors?.length) throw new Error(`${d.Errors.length} not deleted`);
    }
  },
};

const answer = api({ db, files });

export async function handler(event) {
  const { status, body } = await answer({
    method: event.requestContext.http.method, path: event.rawPath, headers: event.headers,
    bytes: event.body === undefined ? null : Buffer.from(event.body, event.isBase64Encoded ? 'base64' : 'utf8'),
  });
  const raw = Buffer.isBuffer(body);
  return { statusCode: status, headers: { 'content-type': raw ? 'application/octet-stream' : 'application/json', 'cache-control': 'no-store' },
    isBase64Encoded: raw, body: raw ? body.toString('base64') : JSON.stringify(body) };
}
