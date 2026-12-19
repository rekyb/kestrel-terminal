# Fails if any network-capable crate is in the normal dependency graph.
# Type-only crates (http, url, gpui_http_client) are allowed.
$ErrorActionPreference = 'Stop'

$deny = @(
    'reqwest', 'hyper', 'h2', 'ureq', 'curl', 'isahc', 'rustls', 'native-tls',
    'openssl', 'tungstenite', 'async-tungstenite', 'quinn', 'surf'
)

$lines = cargo tree --workspace -e normal --prefix none
if ($LASTEXITCODE -ne 0) {
    Write-Output 'privacy check: cargo tree failed'
    exit 2
}

# Each line looks like: "name vX.Y.Z (path) (*)"; the crate name is the first token.
$names = $lines | ForEach-Object { ($_ -split '\s+')[0] } | Sort-Object -Unique
$offenders = @($names | Where-Object { $deny -contains $_ })

if ($offenders.Count -gt 0) {
    Write-Output 'privacy check: FAILED, network crates in dependency graph:'
    $offenders | ForEach-Object { Write-Output "  $_" }
    exit 1
}

Write-Output 'privacy check: ok'
exit 0
