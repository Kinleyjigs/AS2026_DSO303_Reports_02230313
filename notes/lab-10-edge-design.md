# Lab 10 - Transcript Delivery Design (Exercise 4)

The registrar's requirements are: no transcript without a valid session token, and the check must not cost an origin request; a corrected transcript must stop being served within five minutes, without re-fetching unchanged transcripts every five minutes; a report of refused requests by faculty for the Dean's office; and the system must keep working when one edge location cannot reach the origin.

## 1. Where each piece of logic runs

**Checking the session token: viewer-request.** This check must happen on every request, before the cache, so that a refused request never reaches the origin. If the token is an HMAC-signed token (for example a JWT with HS256), I would use a **CloudFront Function**, because it runs at viewer-request, is much cheaper per request than Lambda@Edge, and its `cloudfront-js-2.0` runtime has an HMAC function. The signing key would be kept in **CloudFront KeyValueStore**, so it can be rotated without changing code. If the portal signs tokens with RSA (RS256), I would use **Lambda@Edge at viewer-request** instead, which is what this lab built. I would check this first by reading the CloudFront Functions documentation for the exact crypto methods it supports.

**Normalising the URI: viewer-request, in the same function.** Lowercasing the URI is cheap and must happen before the cache key is calculated, so it belongs in the same function as the token check.

**Security headers and cache policy: Lambda@Edge at origin-response.** This runs once per cache miss, and the headers are stored with the cached object. At viewer-response it would run on every request for the same result. (A CloudFront response headers policy can also add fixed security headers with no code at all, and I would consider using that instead of a function.)

**Telling the registrar about a corrected transcript: a regional function.** This happens after an upload, and no viewer is waiting, so it is the S3-triggered notifier in `us-east-1`, not an edge function.

**The refusal report: not a function at all** (see section 4).

## 2. The cache key
The cache key is the **normalised URI only**. The URI already names exactly one student's transcript, so nothing else is needed to tell objects apart.

I would deliberately **not** put the session token, cookies or the `Authorization` header in the cache key. Every user and every session has a different token, so each request would become its own cache entry and the hit rate would drop to almost zero. The token is checked at viewer-request before the cache, so it does not need to be in the key to be safe. I would also leave out the query string, `User-Agent` and `Accept-Language`, because the transcript is the same for all of them.

This lab forwarded `x-usms-student` and made it part of the key. In this design the token check happens before the cache, so I would remove that header from the key. Because a student can only request their own URI, the token check is what stops one student reading another's transcript, not the cache key. That means the function must check that the student id in the token matches the student id in the URI.

## 3. Five-minute corrections without re-fetching unchanged transcripts
These two requirements pull in opposite directions, and there are two reasonable ways to meet both.

**Option A - short edge TTL with revalidation.** Set `s-maxage=300` so CloudFront treats a cached copy as stale after five minutes. When it is stale, CloudFront sends a conditional request to the origin (`If-None-Match` with the ETag). If the transcript has not changed, S3 replies `304 Not Modified` with no body, and CloudFront keeps serving its copy. So an unchanged transcript costs one small request every five minutes, not a full re-download. A corrected transcript has a new ETag, so it is fetched within five minutes. This is simple and needs no extra code.

**Option B - long TTL with invalidation on correction.** Set a long `s-maxage` (for example one day). When a corrected transcript is uploaded, the S3-triggered regional function calls the CloudFront `CreateInvalidation` API for that one path. Unchanged transcripts are never re-checked, and corrections are usually gone from the edge within minutes. The cost is more moving parts: if the invalidation call fails, the old transcript is served for up to a day, so the function needs retries and an alarm. Invalidations also cost money past the free monthly allowance.

Either way, `max-age` for the browser should stay short (300 seconds or less), because CloudFront cannot invalidate a copy in someone's browser.

**What I would measure first:** how often transcripts are actually corrected, and the cache hit ratio. If corrections are rare (a few per day) and Option A's revalidation requests are a large share of origin traffic, I would switch to Option B. If corrections are frequent, Option A is cheaper and safer.

## 4. Where the refusal report comes from
Lambda@Edge logs land in the CloudWatch region nearest each viewer, so they are spread across many regions and are a poor source for one report. Instead I would use **CloudFront standard access logs**, delivered to a single S3 bucket. Every request is recorded with its status code and URI, including the 403s that viewer-request returns. A scheduled query in **Amazon Athena** would count the 403 rows. To group them by faculty, either the URI must contain the faculty, or the report joins the student id from the URI with the student records table. If the Dean's office needs the numbers within seconds, CloudFront real-time logs to Kinesis Data Streams are an option, but a daily report does not need that.

## 5. Where an edge function is the wrong tool
The **Dean's report** is not on the request path at all. Nobody is waiting for it, and it needs data from every edge location in one place. An edge function would be the wrong tool. A scheduled job in one region (Athena on the access logs) is the right one. The same is true of notifying the registrar about a correction, which is why the notifier is regional.

**Surviving an edge location that cannot reach the origin** is also not solved by an edge function. I would use CloudFront features: an **origin group** with a second origin (a copy of the bucket in another region, kept in sync with S3 replication) for failover, **Origin Shield** so that edge locations reach the origin through one regional layer, and `stale-if-error` in `Cache-Control` so CloudFront can serve the cached copy if the origin is unreachable. The trade-off is that a stale transcript may be served during an outage. I think that is acceptable for transcripts, but the registrar should agree to it.
