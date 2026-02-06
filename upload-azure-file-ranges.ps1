# Azure Files FileREST: create file then upload ranges (< 4 MiB each).

$storageAccount = "ENTER_STORAGE_ACCOUNT_NAME"
$shareName = "ENTER_SHARE_NAME"
$filePath = "demo/demo.bin" # e.g., Path within the share

$script:VerboseRequests = $true

$fileSizeBytes = 16MB
$chunkSizeBytes = 4MB

if ($chunkSizeBytes -gt 4MB) {
    throw "chunkSizeBytes must be <= 4 MiB for Azure Files Put Range."
}

$demoFolder = Join-Path $PSScriptRoot "demo"
$localFile = Join-Path $demoFolder "demo.bin"

function New-FixedFile {
    param(
        [string]$Path,
        [long]$SizeBytes,
        [int]$BlockBytes = 1MB
    )

    $buffer = New-Object byte[] $BlockBytes
    for ($i = 0; $i -lt $buffer.Length; $i++) {
        $buffer[$i] = 0x41 # 'A'
    }

    $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    try {
        $remaining = $SizeBytes
        while ($remaining -gt 0) {
            $toWrite = [Math]::Min($remaining, $BlockBytes)
            $fs.Write($buffer, 0, $toWrite)
            $remaining -= $toWrite
        }
    }
    finally {
        $fs.Dispose()
    }
}

function New-AzureFileClient {
    $handler = New-Object System.Net.Http.HttpClientHandler
    $client = New-Object System.Net.Http.HttpClient($handler)
    return $client
}

function Get-AzureStorageAccessToken {
    $token = az account get-access-token --resource https://storage.azure.com/ --query accessToken -o tsv
    if (-not $token) {
        throw "Failed to acquire Azure AD access token. Run az login and ensure you have access to the storage account."
    }
    return $token
}

function Invoke-AzureFileRequest {
    param(
        [System.Net.Http.HttpClient]$Client,
        [string]$Method,
        [string]$Uri,
        [hashtable]$Headers,
        [byte[]]$BodyBytes
    )

    if ($script:VerboseRequests) {
        Write-Host "--> $Method $Uri"
        foreach ($key in $Headers.Keys) {
            Write-Host "    ${key}: $($Headers[$key])"
        }
    }

    $absoluteUri = $null
    if ($Uri -is [System.Uri]) {
        $absoluteUri = $Uri
    }
    else {
        if (-not [System.Uri]::TryCreate($Uri, [System.UriKind]::Absolute, [ref]$absoluteUri)) {
            throw "Invalid URI: $Uri"
        }
    }

    $request = New-Object System.Net.Http.HttpRequestMessage($Method, $absoluteUri)

    foreach ($key in $Headers.Keys) {
        $null = $request.Headers.TryAddWithoutValidation($key, $Headers[$key])
    }

    if ($BodyBytes -ne $null) {
        $content = New-Object System.Net.Http.ByteArrayContent -ArgumentList (, $BodyBytes)
        $request.Content = $content
    }

    $response = $Client.SendAsync($request).GetAwaiter().GetResult()
    if (-not $response.IsSuccessStatusCode) {
        $status = [int]$response.StatusCode
        $reason = $response.ReasonPhrase
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        throw "Request failed: $status $reason`n$body"
    }
}

function New-AzureFileDirectory {
    param(
        [System.Net.Http.HttpClient]$Client,
        [string]$StorageAccount,
        [string]$ShareName,
        [string]$DirectoryPath,
        [string]$AccessToken
    )

    if ([string]::IsNullOrWhiteSpace($DirectoryPath)) {
        return
    }

    $segments = $DirectoryPath -split "/" | Where-Object { $_ -ne "" }
    if ($segments.Count -eq 0) {
        return
    }
    $current = ""

    foreach ($segment in $segments) {
        if ($current) {
            $current = "$current/$segment"
        }
        else {
            $current = $segment
        }

        $dirBuilder = [System.UriBuilder]::new("https", "${StorageAccount}.file.core.windows.net")
        $dirBuilder.Path = "/$ShareName/$current"
        $dirBuilder.Query = "restype=directory"
        $dirUri = $dirBuilder.Uri
        $headers = @{
            "x-ms-date" = (Get-Date).ToUniversalTime().ToString("R")
            "x-ms-version" = "2023-11-03"
            "x-ms-type" = "Directory"
            "x-ms-file-attributes" = "None"
            "x-ms-file-creation-time" = "Now"
            "x-ms-file-last-write-time" = "Now"
            "x-ms-file-permission" = "inherit"
            "x-ms-file-request-intent" = "backup"
            "Authorization" = "Bearer $AccessToken"
        }

        try {
            Invoke-AzureFileRequest -Client $Client -Method "PUT" -Uri $dirUri -Headers $headers -BodyBytes @()
        }
        catch {
            if ($_.Exception.Message -match "ResourceAlreadyExists") {
                continue
            }
            throw
        }
    }
}

if (-not (Test-Path $demoFolder)) {
    $null = New-Item -ItemType Directory -Path $demoFolder
}

if (-not (Test-Path $localFile)) {
    New-FixedFile -Path $localFile -SizeBytes $fileSizeBytes
}

$baseUri = "https://$storageAccount.file.core.windows.net/$shareName/$filePath"
$uri = $baseUri

$client = New-AzureFileClient
$accessToken = Get-AzureStorageAccessToken

try {
    $directoryPath = Split-Path -Path $filePath -Parent
    New-AzureFileDirectory -Client $client -StorageAccount $storageAccount -ShareName $shareName -DirectoryPath $directoryPath -AccessToken $accessToken

    $createHeaders = @{
        "x-ms-date" = (Get-Date).ToUniversalTime().ToString("R")
        "x-ms-version" = "2023-11-03"
        "x-ms-type" = "file"
        "x-ms-content-length" = "$fileSizeBytes"
        "x-ms-file-request-intent" = "backup"
        "Authorization" = "Bearer $accessToken"
    }

    Invoke-AzureFileRequest -Client $client -Method "PUT" -Uri $uri -Headers $createHeaders -BodyBytes @()

    $fs = [System.IO.File]::OpenRead($localFile)
    try {
        $buffer = New-Object byte[] $chunkSizeBytes
        $offset = 0L

        while (($read = $fs.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $chunk = if ($read -eq $buffer.Length) { $buffer } else { $buffer[0..($read - 1)] }
            $rangeEnd = $offset + $read - 1

            $rangeHeaders = @{
                "x-ms-date" = (Get-Date).ToUniversalTime().ToString("R")
                "x-ms-version" = "2023-11-03"
                "x-ms-range" = "bytes=$offset-$rangeEnd"
                "x-ms-write" = "update"
                "x-ms-file-request-intent" = "backup"
                "Authorization" = "Bearer $accessToken"
            }

            $rangeBuilder = [System.UriBuilder]::new($baseUri)
            $rangeBuilder.Query = "comp=range"
            $rangeUri = $rangeBuilder.Uri

            Invoke-AzureFileRequest -Client $client -Method "PUT" -Uri $rangeUri -Headers $rangeHeaders -BodyBytes $chunk
            $offset += $read
        }
    }
    finally {
        $fs.Dispose()
    }
}
finally {
    $client.Dispose()
}

Write-Host "Uploaded $localFile to $baseUri"
