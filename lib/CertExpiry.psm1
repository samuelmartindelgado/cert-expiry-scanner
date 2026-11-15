<#
    CertExpiry.psm1 - Utilidades de solo lectura para revisar la caducidad de los
    certificados del equipo local (almacenes de maquina, Escritorio remoto e IIS).
    No escribe nada en el equipo ni se conecta a otros equipos.
#>

function Get-CertDaysRemaining {
    <#
        .SYNOPSIS
        Dias completos que faltan hasta la caducidad (negativo si ya caduco).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory = $true)]
        [datetime] $NotAfter,
        [datetime] $Now = (Get-Date)
    )

    return [int][math]::Floor(($NotAfter - $Now).TotalDays)
}

function Get-CertStatus {
    <#
        .SYNOPSIS
        Estado de un certificado segun los dias que le quedan.

        .DESCRIPTION
        Devuelve 'Caducado', 'Critico', 'Aviso' u 'OK'. Los limites son inclusivos:
        si quedan exactamente -CriticalDays dias el estado es 'Critico' y si quedan
        exactamente -WarnDays dias el estado es 'Aviso'.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [datetime] $NotAfter,
        [Parameter(Mandatory = $true)]
        [int] $WarnDays,
        [Parameter(Mandatory = $true)]
        [int] $CriticalDays,
        [datetime] $Now = (Get-Date)
    )

    if ($NotAfter -lt $Now) {
        return 'Caducado'
    }

    $days = Get-CertDaysRemaining -NotAfter $NotAfter -Now $Now
    if ($days -le $CriticalDays) {
        return 'Critico'
    }
    if ($days -le $WarnDays) {
        return 'Aviso'
    }
    return 'OK'
}

function Get-StoreCertificates {
    <#
        .SYNOPSIS
        Lee un almacen de certificados del equipo local.

        .DESCRIPTION
        Devuelve una fila por certificado de Cert:\LocalMachine\<StoreName>.
        Si el almacen no existe o no se puede leer no devuelve nada.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StoreName
    )

    $storePath = "Cert:\LocalMachine\$StoreName"

    try {
        if (-not (Test-Path -LiteralPath $storePath -ErrorAction Stop)) {
            Write-Verbose "El almacen '$StoreName' no existe; se omite."
            return
        }
        $certificates = Get-ChildItem -LiteralPath $storePath -ErrorAction Stop
    }
    catch {
        Write-Verbose "No se pudo leer el almacen '$StoreName': $($_.Exception.Message)"
        return
    }

    foreach ($certificate in $certificates) {
        $hasPrivateKey = $false
        try {
            $hasPrivateKey = [bool]$certificate.HasPrivateKey
        }
        catch {
            $hasPrivateKey = $false
        }

        [pscustomobject]@{
            Almacen           = $StoreName
            Asunto            = [string]$certificate.Subject
            Emisor            = [string]$certificate.Issuer
            Caduca            = [datetime]$certificate.NotAfter
            Huella            = ([string]$certificate.Thumbprint).ToUpperInvariant()
            TieneClavePrivada = $hasPrivateKey
        }
    }
}

function Get-RdpCertificateThumbprint {
    <#
        .SYNOPSIS
        Huella del certificado que usa el Escritorio remoto (RDP-Tcp).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    try {
        $setting = Get-CimInstance -Namespace 'root/cimv2/TerminalServices' `
            -ClassName 'Win32_TSGeneralSetting' `
            -Filter "TerminalName='RDP-Tcp'" `
            -ErrorAction Stop
    }
    catch {
        Write-Verbose "No se pudo consultar la configuracion de RDP: $($_.Exception.Message)"
        return $null
    }

    if ($null -eq $setting) {
        return $null
    }

    $thumbprint = ([string]$setting.SSLCertificateSHA1Hash) -replace '[^0-9A-Fa-f]', ''
    if ([string]::IsNullOrWhiteSpace($thumbprint)) {
        return $null
    }

    return $thumbprint.ToUpperInvariant()
}

function Get-IisBindingThumbprints {
    <#
        .SYNOPSIS
        Enlaces HTTPS de IIS y la huella de su certificado.

        .DESCRIPTION
        Lee la salida de 'netsh http show sslcert' (no necesita el modulo de IIS)
        y devuelve pares @{ Binding; Thumbprint }. Si no hay enlaces devuelve una
        lista vacia.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $bindings = @()

    try {
        if (-not (Test-Path -LiteralPath 'Cert:\' -ErrorAction Stop)) {
            return $bindings
        }
        $lines = @(& netsh.exe http show sslcert 2>$null)
    }
    catch {
        Write-Verbose "No se pudo leer los enlaces SSL de IIS: $($_.Exception.Message)"
        return $bindings
    }

    if (-not $lines -or $lines.Count -eq 0) {
        return $bindings
    }

    $bindingPattern = '(?<binding>(?:\[[0-9A-Fa-f:]+\]|\d{1,3}(?:\.\d{1,3}){3}|[A-Za-z0-9*][A-Za-z0-9.*-]*):\d{1,5})\s*$'
    $currentBinding = $null

    foreach ($line in $lines) {
        $text = [string]$line
        if ([string]::IsNullOrWhiteSpace($text)) {
            continue
        }

        if ($text -match $bindingPattern) {
            $currentBinding = $Matches['binding']
            continue
        }

        if ($currentBinding -and $text -match '\b(?<hash>[0-9A-Fa-f]{40})\b') {
            $bindings += @{
                Binding    = $currentBinding
                Thumbprint = $Matches['hash'].ToUpperInvariant()
            }
            $currentBinding = $null
        }
    }

    return $bindings
}

function Find-LocalMachineCertificate {
    <#
        .SYNOPSIS
        Busca un certificado por huella en los almacenes de la maquina.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Thumbprint,
        [string[]] $StoreName = @('My')
    )

    $stores = @(@($StoreName) + @('My', 'WebHosting', 'Remote Desktop') | Select-Object -Unique)
    foreach ($store in $stores) {
        if ([string]::IsNullOrWhiteSpace($store)) {
            continue
        }
        $certPath = "Cert:\LocalMachine\$store\$Thumbprint"
        try {
            if (Test-Path -LiteralPath $certPath -ErrorAction Stop) {
                return Get-Item -LiteralPath $certPath -ErrorAction Stop
            }
        }
        catch {
            Write-Verbose "No se pudo leer '$certPath': $($_.Exception.Message)"
        }
    }

    return $null
}

function Get-CertExpiryReport {
    <#
        .SYNOPSIS
        Informe unificado de certificados del equipo local.

        .DESCRIPTION
        Une los almacenes indicados, el certificado del Escritorio remoto y los
        enlaces HTTPS de IIS en filas ordenadas por dias restantes.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [int] $WarnDays = 30,
        [int] $CriticalDays = 7,
        [string[]] $StoreName = @('My', 'WebHosting', 'Remote Desktop')
    )

    $now = Get-Date
    $collected = @()

    foreach ($store in @($StoreName)) {
        if ([string]::IsNullOrWhiteSpace($store)) {
            continue
        }
        $collected += @(Get-StoreCertificates -StoreName $store)
    }

    # Un mismo certificado puede estar en varios almacenes: se agrupa por huella.
    $byThumbprint = [ordered]@{}
    foreach ($certificate in $collected) {
        $key = [string]$certificate.Huella
        if ($byThumbprint.Contains($key)) {
            if (@($byThumbprint[$key].Almacenes) -notcontains $certificate.Almacen) {
                $byThumbprint[$key].Almacenes += $certificate.Almacen
            }
        }
        else {
            $byThumbprint[$key] = @{
                Certificate = $certificate
                Almacenes   = @($certificate.Almacen)
            }
        }
    }

    # Servicios que usan cada huella.
    $usage = @{}

    $rdpThumbprint = Get-RdpCertificateThumbprint
    if ($rdpThumbprint) {
        $usage[$rdpThumbprint] = @('Escritorio remoto')
    }

    foreach ($binding in @(Get-IisBindingThumbprints)) {
        if ($null -eq $binding) {
            continue
        }
        $bindingThumbprint = [string]$binding['Thumbprint']
        $bindingLabel = 'HTTPS ' + [string]$binding['Binding']
        if ([string]::IsNullOrWhiteSpace($bindingThumbprint)) {
            continue
        }
        if ($usage.ContainsKey($bindingThumbprint)) {
            $usage[$bindingThumbprint] += $bindingLabel
        }
        else {
            $usage[$bindingThumbprint] = @($bindingLabel)
        }
    }

    # Si RDP o IIS usan un certificado que no esta en los almacenes revisados,
    # se busca para poder avisar de su caducidad.
    foreach ($thumbprint in @($usage.Keys)) {
        if ($byThumbprint.Contains($thumbprint)) {
            continue
        }
        $certificate = Find-LocalMachineCertificate -Thumbprint $thumbprint -StoreName $StoreName
        if ($null -eq $certificate) {
            continue
        }
        $hasPrivateKey = $false
        try {
            $hasPrivateKey = [bool]$certificate.HasPrivateKey
        }
        catch {
            $hasPrivateKey = $false
        }
        $byThumbprint[$thumbprint] = @{
            Certificate = [pscustomobject]@{
                Almacen           = 'LocalMachine'
                Asunto            = [string]$certificate.Subject
                Emisor            = [string]$certificate.Issuer
                Caduca            = [datetime]$certificate.NotAfter
                Huella            = $thumbprint
                TieneClavePrivada = $hasPrivateKey
            }
            Almacenes   = @('LocalMachine')
        }
    }

    $rows = foreach ($key in @($byThumbprint.Keys)) {
        $entry = $byThumbprint[$key]
        $certificate = $entry.Certificate
        $notAfter = [datetime]$certificate.Caduca
        $usedBy = ''
        if ($usage.ContainsKey($key)) {
            $usedBy = (@($usage[$key]) | Select-Object -Unique) -join ', '
        }

        [pscustomobject]@{
            Almacen           = (@($entry.Almacenes) -join ' / ')
            Asunto            = [string]$certificate.Asunto
            Emisor            = [string]$certificate.Emisor
            Caduca            = $notAfter
            DiasRestantes     = Get-CertDaysRemaining -NotAfter $notAfter -Now $now
            Estado            = Get-CertStatus -NotAfter $notAfter -WarnDays $WarnDays -CriticalDays $CriticalDays -Now $now
            Huella            = [string]$certificate.Huella
            UsadoPor          = $usedBy
            TieneClavePrivada = [bool]$certificate.TieneClavePrivada
        }
    }

    return @($rows | Sort-Object -Property DiasRestantes, Asunto)
}

function ConvertTo-CertHtmlEncoded {
    <#
        .SYNOPSIS
        Escapa texto para insertarlo en el HTML.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [string] $Text
    )

    if ($null -eq $Text) {
        return ''
    }

    return [System.Net.WebUtility]::HtmlEncode($Text)
}

function ConvertTo-CertHtml {
    <#
        .SYNOPSIS
        Genera un informe HTML autonomo con el resultado del analisis.

        .DESCRIPTION
        El fichero no depende de recursos externos: el CSS va incluido y no usa
        JavaScript.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]] $Rows,
        [Parameter(Mandatory = $true)]
        [string] $Path
    )

    $rowList = @(@($Rows) | Where-Object { $null -ne $_ })
    $statuses = @('Caducado', 'Critico', 'Aviso', 'OK')

    $counts = @{}
    foreach ($status in $statuses) {
        $counts[$status] = @($rowList | Where-Object { $_.Estado -eq $status }).Count
    }

    $machineName = [Environment]::MachineName
    $generated = Get-Date -Format 'yyyy-MM-dd HH:mm'
    $problemCount = $counts['Caducado'] + $counts['Critico'] + $counts['Aviso']

    $bodyRows = foreach ($row in $rowList) {
        $status = [string]$row.Estado
        $cssClass = switch ($status) {
            'Caducado' { 'caducado' }
            'Critico' { 'critico' }
            'Aviso' { 'aviso' }
            default { 'ok' }
        }
        $expires = ''
        if ($null -ne $row.Caduca) {
            $expires = ([datetime]$row.Caduca).ToString('yyyy-MM-dd HH:mm')
        }
        $keyCell = 'No'
        if ($row.TieneClavePrivada) {
            $keyCell = 'Si'
        }

        '<tr class="{0}"><td>{1}</td><td>{2}</td><td>{3}</td><td>{4}</td><td class="num">{5}</td><td><strong>{6}</strong></td><td class="mono">{7}</td><td>{8}</td><td>{9}</td></tr>' -f `
            $cssClass,
            (ConvertTo-CertHtmlEncoded ([string]$row.Almacen)),
            (ConvertTo-CertHtmlEncoded ([string]$row.Asunto)),
            (ConvertTo-CertHtmlEncoded ([string]$row.Emisor)),
            $expires,
            (ConvertTo-CertHtmlEncoded ([string]$row.DiasRestantes)),
            (ConvertTo-CertHtmlEncoded $status),
            (ConvertTo-CertHtmlEncoded ([string]$row.Huella)),
            (ConvertTo-CertHtmlEncoded ([string]$row.UsadoPor)),
            $keyCell
    }

    if (-not $bodyRows) {
        $bodyRows = @('<tr><td colspan="9" class="empty">No se han encontrado certificados en el equipo.</td></tr>')
    }

    $okMessage = ''
    if ($problemCount -eq 0) {
        $okMessage = '<p class="banner-ok">Todo correcto: ningun certificado caducado ni proximo a caducar.</p>'
    }
    else {
        $okMessage = '<p class="banner-bad">Hay {0} certificado(s) que requieren atencion.</p>' -f $problemCount
    }

    $html = @"
<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Certificados de $machineName</title>
<style>
  :root { color-scheme: light dark; }
  body { font-family: "Segoe UI", Arial, sans-serif; margin: 24px; background: #f5f6f8; color: #1c1e21; }
  h1 { font-size: 22px; margin: 0 0 4px 0; }
  .meta { color: #555; margin: 0 0 18px 0; font-size: 14px; }
  .cards { display: flex; flex-wrap: wrap; gap: 12px; margin-bottom: 18px; }
  .card { background: #fff; border-radius: 8px; padding: 12px 18px; min-width: 120px; border: 1px solid #dfe3e8; }
  .card .label { font-size: 12px; text-transform: uppercase; letter-spacing: .04em; color: #666; }
  .card .value { font-size: 24px; font-weight: 700; }
  .banner-ok { background: #e6f4ea; border: 1px solid #b7dfc0; color: #1e4620; padding: 12px 16px; border-radius: 8px; }
  .banner-bad { background: #fdecea; border: 1px solid #f5c2c0; color: #611a15; padding: 12px 16px; border-radius: 8px; }
  table { border-collapse: collapse; width: 100%; background: #fff; border: 1px solid #dfe3e8; border-radius: 8px; overflow: hidden; }
  th, td { padding: 8px 10px; text-align: left; font-size: 13px; border-bottom: 1px solid #eceff2; vertical-align: top; }
  th { background: #eef1f4; font-size: 12px; text-transform: uppercase; letter-spacing: .03em; }
  td.num { text-align: right; }
  td.mono { font-family: Consolas, "Courier New", monospace; font-size: 11px; word-break: break-all; }
  tr.caducado { background: #fdecea; }
  tr.caducado td { color: #8a1c14; font-weight: 600; }
  tr.critico { background: #fdecea; }
  tr.critico td { color: #a3271d; }
  tr.aviso { background: #fff4e0; }
  tr.aviso td { color: #7a4a00; }
  tr.ok td { color: #1f3d24; }
  td.empty { text-align: center; color: #666; padding: 24px; }
  footer { margin-top: 16px; font-size: 12px; color: #666; }
  @media (prefers-color-scheme: dark) {
    body { background: #16181c; color: #e6e8eb; }
    .card, table { background: #1e2128; border-color: #343a44; }
    th { background: #272b33; }
    td, th { border-color: #343a44; }
    tr.caducado { background: #3a1c1a; }
    tr.caducado td { color: #ffb4ab; }
    tr.critico { background: #3a1c1a; }
    tr.critico td { color: #ffc4bb; }
    tr.aviso { background: #3a2e18; }
    tr.aviso td { color: #ffd79a; }
    tr.ok td { color: #bfe3c5; }
    .banner-ok { background: #1d3323; border-color: #2f5c3a; color: #c7f0d2; }
    .banner-bad { background: #3a1c1a; border-color: #6d2a26; color: #ffd0cc; }
  }
</style>
</head>
<body>
<h1>Certificados de $machineName</h1>
<p class="meta">Generado el $generated. Solo lectura: no se ha modificado nada en el equipo.</p>
<div class="cards">
  <div class="card"><div class="label">Total</div><div class="value">$($rowList.Count)</div></div>
  <div class="card"><div class="label">Caducado</div><div class="value">$($counts['Caducado'])</div></div>
  <div class="card"><div class="label">Critico</div><div class="value">$($counts['Critico'])</div></div>
  <div class="card"><div class="label">Aviso</div><div class="value">$($counts['Aviso'])</div></div>
  <div class="card"><div class="label">OK</div><div class="value">$($counts['OK'])</div></div>
</div>
$okMessage
<table>
<thead>
<tr><th>Almacen</th><th>Asunto</th><th>Emisor</th><th>Caduca</th><th>Dias</th><th>Estado</th><th>Huella</th><th>Usado por</th><th>Clave</th></tr>
</thead>
<tbody>
$($bodyRows -join "`r`n")
</tbody>
</table>
<footer>Generado por cert-expiry-scanner. Los datos son del propio equipo local.</footer>
</body>
</html>
"@

    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    $html | Out-File -LiteralPath $Path -Encoding UTF8
}

Export-ModuleMember -Function @(
    'Get-CertStatus'
    'Get-StoreCertificates'
    'Get-RdpCertificateThumbprint'
    'Get-IisBindingThumbprints'
    'Get-CertExpiryReport'
    'ConvertTo-CertHtml'
)
