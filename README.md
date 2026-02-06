# azure-files-range-upload

Demonstrates Azure Files FileREST upload using a file create call and multiple range writes under 4 MiB.

## What it does
- Creates a file with the final size using `x-ms-content-length`
- Uploads the content in chunks via `PUT ?comp=range` with `x-ms-write: update`
- Sets `x-ms-range` for each byte range
- Creates missing directories in the share path

## Prerequisites
- Azure CLI logged in (`az login`)
- Storage account and share already exist
- Entra ID data-plane permission on the storage account or share

## Configure
Edit these values in the script:
- `storageAccount`
- `shareName`
- `filePath` (path inside the share, e.g. `demo/demo.bin`)

## Run
```powershell
./upload-azure-file-ranges.ps1
```

## Chunked upload logic (portable)
1) Create the file with the final size.
2) Split the content into chunks <= 4 MiB.
3) For each chunk, send a `PUT` request with:
	- `comp=range` query
	- `x-ms-write: update`
	- `x-ms-range: bytes=<start>-<end>`
4) Repeat until all bytes are written.

## Headers used
File create:
- `x-ms-type: file`
- `x-ms-content-length: <totalBytes>`
- `x-ms-date`, `x-ms-version`, `Authorization`

Range upload:
- `x-ms-write: update`
- `x-ms-range: bytes=<start>-<end>`
- `x-ms-date`, `x-ms-version`, `Authorization`

Directory create:
- `restype=directory` query
- `x-ms-file-attributes: None`
- `x-ms-file-creation-time: Now`
- `x-ms-file-last-write-time: Now`
- `x-ms-file-permission: inherit`
- `x-ms-date`, `x-ms-version`, `Authorization`