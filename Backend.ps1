# Create a simple HTTP server in PowerShell to serve the File Explorer API
Add-Type -AssemblyName System.Web
$url = "http://localhost:3000/"
$rootPath = "\\10.199.100.4\PPC Share"

function Get-Files {
    param($subPath)
    if ($null -eq $subPath) { $subPath = "" }
    $fullPath = Join-Path $rootPath $subPath
    # Clearer Security Check
    $normRoot = $rootPath.TrimEnd('\').ToLower()
    $normFull = $fullPath.TrimEnd('\').ToLower()
    if (-not $normFull.StartsWith($normRoot)) { 
        Write-Host "SECURITY BLOCKED: $normFull vs $normRoot"
        return @{ error = "Access Denied" } 
    }
    if (-not (Test-Path -LiteralPath $fullPath)) { 
        Write-Host "X PATH: $fullPath"
        return @{ error = "Path not reachable: $subPath" } 
    }

    try {
        $items = Get-ChildItem -LiteralPath $fullPath -ErrorAction Stop
        $results = @()
        foreach ($item in $items) {
            $rPath = $item.FullName.Replace($rootPath, "").TrimStart('\')
            $results += @{
                name = $item.Name; isDirectory = $item.PSIsContainer; size = if ($item.PSIsContainer) { 0 } else { $item.Length }
                modified = $item.LastWriteTime.ToString("yyyy-MM-ddTHH:mm:ss"); path = $rPath
            }
        }
        $crumbs = if ($subPath) { $subPath.Split('\', [System.StringSplitOptions]::RemoveEmptyEntries) } else { @() }
        return @{
            currentPath = $subPath; breadcrumbs = $crumbs
            files = @($results | Sort-Object @{Expression="isDirectory";Descending=$true}, @{Expression="name";Ascending=$true})
        }
    } catch { 
        Write-Host "ERR IN GET-FILES: $($_.Exception.Message)"
        return @{ error = $_.Exception.Message } 
    }
}

# Binary-safe Multipart Parser
function Parse-Multipart {
    param($request)
    $stream = $request.InputStream
    $len = $request.ContentLength64
    $buffer = New-Object byte[] $len
    $bytesRead = 0
    while ($bytesRead -lt $len) {
        $bytesRead += $stream.Read($buffer, $bytesRead, $len - $bytesRead)
    }

    $boundary = ([System.Text.Encoding]::UTF8.GetBytes(("--" + $request.ContentType.Split("=", 2)[1].Split(";")[0].Trim())))
    
    # Find boundary indices
    function IndexOf { param($arr, $pattern, $offset) 
        for ($i = $offset; $i -le ($arr.Length - $pattern.Length); $i++) {
            $match = $true
            for ($j = 0; $j -lt $pattern.Length; $j++) {
                if ($arr[$i+$j] -ne $pattern[$j]) { $match = $false; break }
            }
            if ($match) { return $i }
        }
        return -1
    }

    $start = IndexOf -arr $buffer -pattern $boundary -offset 0
    if ($start -eq -1) { return $null }
    
    # Extract headers for the first part
    $headerEndPattern = [byte[]](13, 10, 13, 10) # CRLFCRLF
    $headerStart = $start + $boundary.Length + 2 # +2 for CRLF
    $headerEnd = IndexOf -arr $buffer -pattern $headerEndPattern -offset $headerStart
    if ($headerEnd -eq -1) { return $null }
    
    $headerStr = [System.Text.Encoding]::UTF8.GetString($buffer[$headerStart..($headerEnd-1)])
    $fileMatch = [regex]::Match($headerStr, 'filename="([^"]+)"')
    $pathMatch = [regex]::Match($headerStr, 'name="path"') # Simplified: we look for path later or assume it's in the headers
    
    if ($fileMatch.Success) {
        $fileName = $fileMatch.Groups[1].Value
        $contentStart = $headerEnd + 4
        $contentEnd = IndexOf -arr $buffer -pattern $boundary -offset $contentStart
        if ($contentEnd -eq -1) { return $null }
    try {
        $stream = $request.InputStream; $len = $request.ContentLength64; $buffer = New-Object byte[] $len
        $read = 0; while ($read -lt $len) { $r = $stream.Read($buffer, $read, $len - $read); if ($r -eq 0) { break }; $read += $r }
        $cType = $request.ContentType; if ($cType -notmatch 'boundary=(.*)') { return $null }
        $boundary = [System.Text.Encoding]::UTF8.GetBytes(("--" + $Matches[1].Split(";")[0].Trim()))
        function Fnd { param($a, $p, $o) 
            for ($i = $o; $i -le ($a.Length - $p.Length); $i++) {
                $m = $true; for ($j = 0; $j -lt $p.Length; $j++) { if ($a[$i+$j] -ne $p[$j]) { $m = $false; break } }; if ($m) { return $i }
            }
            return -1
        }
        $crlf2 = [byte[]](13, 10, 13, 10); $idx1 = Fnd $buffer $boundary 0; if ($idx1 -eq -1) { return $null }
        $hStart = $idx1 + $boundary.Length + 2; $hEnd = Fnd $buffer $crlf2 $hStart; if ($hEnd -eq -1) { return $null }
        $hStr = [System.Text.Encoding]::UTF8.GetString($buffer[$hStart..($hEnd-1)])
        $fM = [regex]::Match($hStr, 'filename="([^"]+)"')
        if ($fM.Success) {
            $dStart = $hEnd + 4; $dEnd = (Fnd $buffer $boundary $dStart) - 4
            return @{ fileName = $fM.Groups[1].Value; bytes = $buffer[$dStart..$dEnd]; path = $request.QueryString["path"] }
        }
    } catch { Write-Host "P-Err: $($_.Exception.Message)" }
    return $null
}

$listener = New-Object System.Net.HttpListener
try {
    $listener.Prefixes.Add($url); $listener.Start()
    Write-Host "PPC Share Explorer Server is RUNNING at $url"

    while ($listener.IsListening) {
        $context = $listener.GetContext(); $request = $context.Request; $response = $context.Response
        try {
            $response.Headers.Add("Access-Control-Allow-Origin", "*"); $response.Headers.Add("Access-Control-Allow-Methods", "GET, POST, OPTIONS"); $response.Headers.Add("Access-Control-Allow-Headers", "Content-Type")
            if ($request.HttpMethod -eq "OPTIONS") { $response.Close(); continue }

            $lPath = $request.Url.LocalPath.ToLower().TrimEnd('/')
            Write-Host "REQ: $($request.HttpMethod) $lPath"

            $resData = @{ status = "ok" }
            $isApi = $false

            if ($lPath -match "/api/files") {
                $isApi = $true
                # Manually decode the query string path to handle characters like & correctly
                $rawPath = $request.QueryString["path"]
                $qPath = [System.Web.HttpUtility]::UrlDecode($rawPath)
                Write-Host "DECODED: $qPath"
                $resData = Get-Files -subPath $qPath
            } elseif ($lPath -match "/api/create-folder") {
                $isApi = $true; $body = (New-Object System.IO.StreamReader($request.InputStream)).ReadToEnd() | ConvertFrom-Json
                $target = Join-Path $rootPath (if($body.parentPath){$body.parentPath}else{""}) | Join-Path -ChildPath $body.folderName
                if (-not (Test-Path $target)) { New-Item -ItemType Directory -Path $target -Force | Out-Null } else { $resData = @{ error = "Already exists" } }
            } elseif ($lPath -match "/api/rename") {
                $isApi = true; $body = (New-Object System.IO.StreamReader($request.InputStream)).ReadToEnd() | ConvertFrom-Json
                Rename-Item -Path (Join-Path $rootPath $body.oldPath) -NewName $body.newName -Force
            } elseif ($lPath -match "/api/upload") {
                $isApi = $true; $file = Parse-Multipart -request $request
                if ($file) { [System.IO.File]::WriteAllBytes((Join-Path $rootPath (if($file.path){$file.path}else{""}) | Join-Path -ChildPath $file.fileName), $file.bytes) }
                else { $resData = @{ error = "Upload parse error" } }
            } elseif ($lPath -match "/api/view") {
                $isApi = $true; $full = Join-Path $rootPath $request.QueryString["path"]
                if (Test-Path $full -PathType Leaf) {
                    if ($full -match "\.xlsx|\.xls|\.docx|\.doc|\.pbix") { $response.Headers.Add("Content-Disposition", "attachment; fileName=`"$([System.IO.Path]::GetFileName($full))`"") }
                    using ($s = New-Object System.IO.FileStream($full, "Open", "Read", "ReadWrite")) { $response.ContentLength64 = $s.Length; $s.CopyTo($response.OutputStream) }
                    $response.Close(); continue
                } else { $response.StatusCode = 404 }
            }

            if ($isApi) {
                $buf = [System.Text.Encoding]::UTF8.GetBytes(($resData | ConvertTo-Json -Depth 5))
                $response.ContentType = "application/json"; $response.OutputStream.Write($buf, 0, $buf.Length)
            } else {
                # Static Page
                $html = [System.IO.File]::ReadAllText((Join-Path $PWD "PPC.html"))
                $buf = [System.Text.Encoding]::UTF8.GetBytes($html); $response.ContentType = "text/html"; $response.OutputStream.Write($buf, 0, $buf.Length)
            }
            $response.Close()
        } catch {
            Write-Host "ERR: $($_.Exception.Message)"
            if ($null -ne $response) { 
                $eB = [System.Text.Encoding]::UTF8.GetBytes((@{ error = $_.Exception.Message } | ConvertTo-Json))
                try { $response.StatusCode = 500; $response.OutputStream.Write($eB, 0, $eB.Length); $response.Close() } catch {}
            }
        }
    }
} catch { Write-Host "F-ERR: $($_.Exception.Message)" } finally { if($listener.IsListening){$listener.Stop()} }
