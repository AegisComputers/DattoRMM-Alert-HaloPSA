# Run with pwsh -NoProfile -File Tests/CustomerDeviceOverrides.ps1
$ErrorActionPreference = 'Stop'
$PSModuleAutoLoadingPreference = 'None'
Import-Module Microsoft.PowerShell.Management, Microsoft.PowerShell.Utility
Import-Module (Join-Path $PSScriptRoot '../Modules/ContractHelper.psm1')

Add-Type @'
public class HttpResponseContext {
    public System.Net.HttpStatusCode StatusCode { get; set; }
    public string Body { get; set; }
}
'@

$fixture = @{
    ClientId = 42
    DeviceUid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
    HasOpenTicket = $false
    FieldValue = '{"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa":"Assured Support","bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb":"Non-Contract"}'
    FieldId = 101
    AssuredSupportTypeId = 21
    ContractTypeId = 8
    DeviceCategory = 'Desktop'
    ContractDeviceSupport = 'All'
}

function Get-AlertingConfig($Path, $DefaultValue) {
    switch ($Path) {
        'ContractManagement.CustomerDeviceOverridesFieldId' { $fixture.FieldId }
        'ContractManagement.AssuredSupportTicketTypeId' { $fixture.AssuredSupportTypeId }
        'ContractManagement.ContractTicketTypeId' { $fixture.ContractTypeId }
        'CustomerAlertRouting.EnableRouting' { $true }
        'AlertConsolidation.EnableConsolidation' { $true }
        'AlertConsolidation.ConsolidatableAlertTypes' { 'Memory Usage' }
        default { $DefaultValue }
    }
}

function Set-DrmmApiParameters($Url, $Key, $SecretKey) {}
function Get-DrmmDevice($DeviceUid) { [pscustomobject]@{ deviceType = @{ category = $fixture.DeviceCategory } } }
function Get-AlertEmailBody($AlertWebhook) {
    @{
        Subject = 'Device: test-device raised Alert: Component Monitor - Test'
        Body = '<p>Test alert</p>'
        Alert = [pscustomobject]@{
            Priority = 'Low'
            alertSourceInfo = @{ deviceUid = $fixture.DeviceUid; deviceName = 'test-device' }
        }
    }
}

function Connect-HaloAPI($URL, $ClientId, $ClientSecret, $Scopes) {}
function Get-HaloReport($Search) { [pscustomobject]@{ id = 1; name = $Search } }
function Invoke-HaloReport($Report, [switch]$IncludeReport) {
    if ($Report.name -like '*Device Report') {
        [pscustomobject]@{ DDattoID = $fixture.DeviceUid; did = 15 }
    }
    elseif ($fixture.HasOpenTicket) {
        [pscustomobject]@{ CFDattoAlertUID = 'test-alert'; tstatusdesc = 'Open'; Faultid = 19 }
    }
}

function Get-AlertHaloType($Alert, $AlertMessage) { 'Component Monitor' }
function Find-DattoAlertHaloSite($DattoSiteName) { 11 }
function Get-HaloClient($Search, $ClientID, [switch]$IncludeDetails) {
    if ($ClientID -and $ClientID -ne $fixture.ClientId) { throw 'Wrong customer details requested' }
    $fields = if ($ClientID -eq 42) { @([pscustomobject]@{ id = 101; value = $fixture.FieldValue }) }
    [pscustomobject]@{ id = $fixture.ClientId; customfields = $fields }
}

function Get-HaloContract($ClientID, [switch]$FullObjects) {
    [pscustomobject]@{
        id = 123
        ref = 'TestMSA'
        site_id = 11
        start_date = '2025-01-01'
        customfields = @([pscustomobject]@{ name = 'CFDevicesSupported'; value = @(@{ label = $fixture.ContractDeviceSupport }) })
    }
}

function Test-ShouldRouteToCustomer { throw 'An override should route directly to ticket handling' }
function Test-AlertConsolidation($HaloTicketCreate, $AlertWebhook, $TicketScope) {
    $capture.ConsolidationScope = $TicketScope
    $false
}
function Invoke-DefaultAlert($HaloTicketCreate) { $capture.Ticket = $HaloTicketCreate }
function New-HaloAction($Action) {
    if ($fixture.RejectResolutionAction) { throw 'Synthetic Halo rejection' }
    $capture.ResolutionAction = $Action
}
function Set-HaloTicket($Ticket) { $capture.ClosedTicket = $Ticket }
function Get-HaloAction($TicketID, $Count) {}
function New-HaloInvoice($Invoice) { $capture.Invoice = $Invoice }
function Push-OutputBinding($Name, $Value) { $capture.Response = $Value }

function Invoke-TestWebhook($ResolvedAlert) {
    $capture = @{}
    $request = @{
        Body = @{
            alertUID = 'test-alert'
            alertMessage = 'Test'
            dattoSiteDetails = 'Test Site(Test Customer)'
            resolvedAlert = $ResolvedAlert
        }
    }
    $null = & (Join-Path $PSScriptRoot '../Receive-Alert/run.ps1') -Request $request 6>$null
    return $capture
}

function Assert-Equal($Expected, $Actual, $Scenario) {
    if ($Expected -ne $Actual) { throw "$Scenario expected '$Expected', got '$Actual'" }
}

$result = Invoke-TestWebhook 'false'
Assert-Equal 200 ([int]$result.Response.StatusCode) 'Assured Support response'
Assert-Equal 21 $result.Ticket.tickettype_id 'Assured Support ticket type'
Assert-Equal $null $result.Ticket.contract_id 'Assured Support must not inherit the MSA'

$fixture.DeviceUid = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
$result = Invoke-TestWebhook $false
Assert-Equal 200 ([int]$result.Response.StatusCode) 'Non-Contract response with Boolean false'
Assert-Equal 9 $result.Ticket.tickettype_id 'Non-Contract ticket type'
Assert-Equal $null $result.Ticket.contract_id 'Non-Contract must not inherit the MSA'

$fixture.DeviceUid = 'cccccccc-cccc-cccc-cccc-cccccccccccc'
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'Unlisted device retains MSA ticket type'
Assert-Equal 123 $result.Ticket.contract_id 'Unlisted device retains MSA contract'

$fixture.DeviceUid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
$fixture.ClientId = 43
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'Overrides are scoped to the selected customer'

$fixture.ClientId = 42
$fixture.FieldId = 0
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'Unconfigured field preserves the legacy path'
$fixture.FieldId = 101

$fixture.HasOpenTicket = $true
$result = Invoke-TestWebhook 'false'
Assert-Equal $null $result.ResolutionAction 'Active alert must not add resolution labour'

foreach ($uid in @('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa', 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb')) {
    $fixture.DeviceUid = $uid
    $result = Invoke-TestWebhook 'true'
    Assert-Equal 200 ([int]$result.Response.StatusCode) 'Resolved override response'
    Assert-Equal 0 $result.ResolutionAction.chargerate 'Override resolution labour rate'
    Assert-Equal 9 $result.ClosedTicket.status_id 'Override closes the existing ticket'
    Assert-Equal 'API' $result.Invoice.reference 'Override preserves the Halo invoice workflow'
}

$fixture.RejectResolutionAction = $true
$result = Invoke-TestWebhook 'true'
Assert-Equal 500 ([int]$result.Response.StatusCode) 'Failed zero-rate action is surfaced'
Assert-Equal $null $result.ClosedTicket 'Leave the ticket open when the zero-rate action fails'
Assert-Equal $null $result.Invoice 'Do not invoice an override after a failed zero-rate action'
$fixture.RejectResolutionAction = $false

$fixture.DeviceUid = 'cccccccc-cccc-cccc-cccc-cccccccccccc'
$result = Invoke-TestWebhook 'true'
Assert-Equal $false $result.ResolutionAction.ContainsKey('chargerate') 'MSA resolution retains the contract rate'

$fixture.ContractTypeId = 18
$result = Invoke-TestWebhook 'true'
Assert-Equal 0 $result.ResolutionAction.chargerate 'Custom MSA ticket type retains existing automated billing'
$fixture.ContractTypeId = 8

$fixture.DeviceUid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
$fixture.HasOpenTicket = $false
$fixture.AssuredSupportTypeId = 0
$result = Invoke-TestWebhook 'false'
Assert-Equal 500 ([int]$result.Response.StatusCode) 'Missing Assured Support type is surfaced'
Assert-Equal $null $result.Ticket 'Missing Assured Support type must not create an MSA ticket'

$fixture.FieldValue = 'invalid JSON'
$result = Invoke-TestWebhook 'false'
Assert-Equal 500 ([int]$result.Response.StatusCode) 'Malformed customer rules are surfaced'
Assert-Equal $null $result.Ticket 'Malformed customer rules must not create an MSA ticket'

$fixture.AssuredSupportTypeId = 21
$fixture.FieldValue = '{"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa":["Assured Support"]}'
$result = Invoke-TestWebhook 'false'
Assert-Equal 500 ([int]$result.Response.StatusCode) 'Each device must have one destination string'

$fixture.FieldValue = '{"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa":"Assured Support"}'
$result = Invoke-TestWebhook 'false'
Assert-Equal 21 $result.ConsolidationScope.tickettype_id 'Consolidation uses the override destination'
Assert-Equal 42 $result.ConsolidationScope.client_id 'Consolidation uses the selected customer'

$fixture.FieldValue = '{"Servers":"MSA","Workstations":"Assured Support","aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa":"Non-Contract","bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb":"MSA"}'
$fixture.DeviceUid = 'cccccccc-cccc-cccc-cccc-cccccccccccc'
foreach ($category in 'Desktop', 'Laptop', 'Workstation') {
    $fixture.DeviceCategory = $category
    $result = Invoke-TestWebhook 'false'
    Assert-Equal 21 $result.Ticket.tickettype_id "$category uses the Workstations default"
    Assert-Equal $null $result.Ticket.contract_id "$category has no MSA agreement"
}

$fixture.HasOpenTicket = $true
$result = Invoke-TestWebhook 'true'
Assert-Equal 0 $result.ResolutionAction.chargerate 'A workstation override resolves at zero charge'
$fixture.HasOpenTicket = $false

$fixture.DeviceCategory = 'Server'
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'The Servers MSA marker uses contract routing'
Assert-Equal 123 $result.Ticket.contract_id 'A covered server retains its MSA agreement'

$fixture.DeviceCategory = 'Network Device'
$result = Invoke-TestWebhook 'false' 3>$null
Assert-Equal 8 $result.Ticket.tickettype_id 'An unrecognised Datto category keeps normal routing'

$fixture.DeviceCategory = 'Desktop'
$fixture.DeviceUid = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
$result = Invoke-TestWebhook 'false'
Assert-Equal 9 $result.Ticket.tickettype_id 'A device-specific rule takes priority over the workstation default'

$fixture.DeviceUid = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'A device-specific MSA marker restores contract routing'
Assert-Equal 123 $result.Ticket.contract_id 'An eligible workstation gets its agreement through normal routing'

$fixture.ContractDeviceSupport = 'Servers'
$result = Invoke-TestWebhook 'false'
Assert-Equal 9 $result.Ticket.tickettype_id 'A servers-only agreement excludes a workstation even with its MSA marker'
Assert-Equal $null $result.Ticket.contract_id 'An ineligible workstation has no MSA agreement on the ticket'

$fixture.DeviceCategory = 'Server'
$result = Invoke-TestWebhook 'false'
Assert-Equal 8 $result.Ticket.tickettype_id 'A servers-only agreement covers the server'
Assert-Equal 123 $result.Ticket.contract_id 'A servers-only agreement is attached for the covered server'

function Get-HaloTicket($SearchSummary, [switch]$OpenOnly, [switch]$FullObjects) {
    $summary = 'Device: test-device raised Alert: Memory Usage reached 98%'
    [pscustomobject]@{ id = 23; summary = $summary; client_id = 42; site_id = 11; tickettype_id = 21; date_created = '2025-01-01' }
    [pscustomobject]@{ id = 24; summary = $summary; client_id = 42; site_id = 11; tickettype_id = 8; date_created = '2025-01-02' }
    [pscustomobject]@{ id = 25; summary = $summary; client_id = 43; site_id = 12; tickettype_id = 21; date_created = '2025-01-03' }
}

# TicketHandler checks storage at import when a key exists. Stub that boundary.
function New-AzStorageContext { throw 'Storage is outside these tests' }
Import-Module (Join-Path $PSScriptRoot '../Modules/TicketHandler.psm1') 3>$null
$scope = @{ client_id = 42; site_id = 11; tickettype_id = 21 }
$securityTicket = Find-ExistingSecurityAlert -DeviceName 'test-device' -AlertType 'Memory Usage' -TicketScope $scope 6>$null
$memoryTicket = Find-ExistingMemoryUsageAlert -DeviceName 'test-device' -MemoryPercentage 98 -TicketScope $scope 6>$null
Assert-Equal 23 $securityTicket.id 'Security consolidation stays within the override ticket scope'
Assert-Equal 23 $memoryTicket.id 'Memory consolidation stays within the override ticket scope'

Write-Output 'Customer device override checks passed.'
