# A copy in object storage

The server can keep a copy of its data in a bucket that speaks the S3
protocol: Cloudflare R2, Backblaze B2, Hetzner Object Storage, MinIO, Amazon
S3 and others like them. It is off until you link a bucket. Sign in on the
web page, open **Connect**, and fill in the form under Object storage.

## What you fill in

| Field | What |
|---|---|
| Address of the service | The service's own address with no bucket in it, for example `s3.eu-central-003.backblazeb2.com` or `<account>.r2.cloudflarestorage.com` |
| Bucket | Its name. Make it first, private, at the service |
| Folder in the bucket | The only place the server writes and removes. `akroa` unless you change it |
| Region | What the service names. Empty means `us-east-1`. R2 takes `auto` |
| Access key, secret key | A key that can list, write and delete in this bucket. Give it nothing more |

The server tries the key before it saves anything: it writes one small file
in the folder, lists it and removes it. A key that cannot do all three links
nothing, and the page says why.

## What goes there

- `backups/` holds the copies of the database, the same files as
  `data/backups`. A copy holds everything the server knows: transcripts,
  points, memory, and the titles of Private recordings.
- `sound/` holds the sound of finished Work recordings, only when you switch
  on "Also copy the sound of Work recordings". It follows within the hour.

The sound of a Private recording never leaves the machine. Neither does the
sound of a recording that waits for you to say whether it was work.

## How it stays in step

The folder in the bucket holds what the machine holds and nothing more. Each
sync lists the folder, removes what the machine no longer has, then sends
what is new or changed. A sync runs after every database copy, after every
removal, and once an hour.

So the privacy rules reach the bucket with no code of their own:

- Delete or forget something, or turn Work to Private, and the server
  replaces its database copies. The old ones leave the bucket in the same
  sync, and so does the recording's sound.
- Sound leaves the bucket when it leaves the machine, after `AUDIO_DAYS`.
- If the bucket is down, the removal on the machine still happens at once.
  The page says the bucket is not in step, and the server tries again every
  hour until it is.

Turn off versioning and object lock on the bucket. With either on, the
service keeps what the server removed.

## The key

The link is one file, `data/offsite.json`, readable by the server's account
only. It is outside the database, so no database copy carries the bucket's
key. The page never shows either key again. To change one, type the new
value and save. An empty field keeps the saved one.

## Unlink

Unlink asks whether to remove the copies. "Unlink and remove the copies"
empties the folder first. "Unlink, leave the copies" stops copying and
leaves the folder as it is, where the server will never remove anything
again. Pick the first unless you have a reason.

## Restore

Download the newest file from `backups/`, stop the server, copy the file
over `data/db/akroa.sqlite`, and start the server. Sound goes back under
`data/audio/<recording id>/` with the same file names.

## What it is not

The server signs its requests itself with AWS Signature Version 4 and uses
path-style addresses. It sends each file in one request, so a single file
over 5 GB will not go. Files are not encrypted by the server before they
leave: use a private bucket, and the service's own encryption at rest.
