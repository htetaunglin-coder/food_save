# Tests the running store from end to end: owner, food item, booking, pickup.
# Start the store first (start.cmd), then run this (check.cmd).
# If a step fails, copy the whole output and paste it to Codex.
# Keep this file ASCII only: Windows PowerShell 5.1 misreads other characters.

$ErrorActionPreference = 'Stop'
$base = 'http://localhost:8080'
$json = 'application/json'
# Invariant culture: a Thai, Arabic or Finnish Windows would otherwise print a date Java cannot parse.
$invariant = [Globalization.CultureInfo]::InvariantCulture
$stamp = (Get-Date).ToString('yyyyMMddHHmmss', $invariant)
$script:passed = 0
$script:failed = 0

function Step($name, [scriptblock]$action) {
    try {
        $detail = & $action
        $script:passed++
        Write-Host "  [PASS] $name" -ForegroundColor Green
        if ($detail) { Write-Host "         $detail" -ForegroundColor DarkGray }
        return $true
    } catch {
        $script:failed++
        Write-Host "  [FAIL] $name" -ForegroundColor Red
        Write-Host "         $($_.Exception.Message)" -ForegroundColor Yellow
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            Write-Host "         Server said: $($_.ErrorDetails.Message)" -ForegroundColor Yellow
        }
        return $false
    }
}
function Send($method, $path, $session, $body) {
    $params = @{ Method = $method; Uri = "$base$path"; WebSession = $session; ContentType = $json }
    if ($null -ne $body) { $params.Body = ($body | ConvertTo-Json -Compress) }
    Invoke-RestMethod @params
}
function Assert($condition, $message) { if (-not $condition) { throw $message } }

Write-Host ''
Write-Host '  The Good Store - self-test' -ForegroundColor Cyan
Write-Host '  --------------------------' -ForegroundColor Cyan

$up = Step 'Server is running on http://localhost:8080' {
    $text = Invoke-RestMethod "$base/api/health"
    Assert ($text -match 'running') "Unexpected answer: $text"
}
if (-not $up) {
    Write-Host ''
    Write-Host '  The server is not running. Double-click start.cmd, wait for' -ForegroundColor Yellow
    Write-Host '  "The store is running", then run check.cmd again.' -ForegroundColor Yellow
    Write-Host ''
    exit 1
}

Step 'Customer page loads' {
    $page = Invoke-WebRequest "$base/user/index.html" -UseBasicParsing
    Assert ($page.StatusCode -eq 200) "Status $($page.StatusCode)"
} | Out-Null
Step 'Shop owner page loads' {
    $page = Invoke-WebRequest "$base/Shop%20owner%20log%20in%20screen/shop-owner-login.html" -UseBasicParsing
    Assert ($page.StatusCode -eq 200) "Status $($page.StatusCode)"
} | Out-Null
function Page($path, $session) { Invoke-WebRequest "$base$path" -UseBasicParsing -WebSession $session }
Step 'Signed-out visitor sees the landing page, and the app view sends them to sign in' {
    $visitor = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Assert ((Page '/' $visitor).Content -match 'food-grid') 'The landing page did not open for a signed-out visitor'
    $page = Page '/user/app/index.html' $visitor
    Assert ($page.Content -match 'customer-login-form' -and $page.Content -notmatch 'customer-role') 'A signed-out visitor could open the app view'
    $page = Page '/user/app/index.html?role=owner' $visitor
    Assert ($page.Content -match 'owner-login-form' -and $page.Content -notmatch 'customer-role') 'A signed-out visitor could open the owner app view'
    $script = Invoke-WebRequest "$base/user/app/app.js" -UseBasicParsing
    Assert ($script.StatusCode -eq 200 -and $script.Content -match '/api/bookings') 'App script is missing'
    $style = Invoke-WebRequest "$base/user/app/app.css" -UseBasicParsing
    Assert ($style.StatusCode -eq 200) 'App styles are missing'
} | Out-Null

$owner = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$customer = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$email = "check-$stamp@example.com"
$password = 'check-password-123'
$customerEmail = "customer-$stamp@example.com"

Step 'Register a new shop (writes to MySQL)' {
    $r = Send 'POST' '/api/register' $owner @{ shopName = "Self-test shop $stamp"; email = $email; password = $password }
    "shop: $($r.shopName)"
} | Out-Null
Step 'Shop owner can sign in' {
    $fresh = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $r = Send 'POST' '/api/login' $fresh @{ email = $email; password = $password }
    Assert ($r.shopName) 'No shop name in the answer'
    Assert ((Send 'GET' '/api/owner/me' $fresh $null).shopName -eq $r.shopName) 'Owner session did not persist'
    Assert ($null -eq $fresh.Cookies.GetCookies([uri]$base)['gs_owner_remember']) 'Remember Me should be optional'
} | Out-Null
Step 'Owner email cannot register or sign in as a customer' {
    $fresh = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $denied = $false
    try { $null = Send 'POST' '/api/customer/register' $fresh @{ name = 'Test'; email = $email; password = $password } } catch { $denied = [int]$_.Exception.Response.StatusCode -eq 409 }
    Assert $denied 'Owner email was accepted for a customer account'
    $denied = $false
    try { $null = Send 'POST' '/api/customer/login' $fresh @{ email = $email; password = $password } } catch { $denied = [int]$_.Exception.Response.StatusCode -eq 409 }
    Assert $denied 'Customer sign-in did not say this is a shop owner account (409)'
} | Out-Null

# Simulate closing the browser by keeping persistent cookies but dropping JSESSIONID.
$rememberBrowser = New-Object Microsoft.PowerShell.Commands.WebRequestSession
$rememberOwnerCookie = $null
$rememberCustomerCookie = $null
Step 'Remember Me saves separate secure account cookies' {
    $null = Send 'POST' '/api/login' $rememberBrowser @{ email = $email; password = $password; rememberMe = $true }
    $null = Send 'POST' '/api/customer/register' $rememberBrowser @{ name = 'Remember test'; email = "remember-$stamp@example.com"; password = $password; rememberMe = $true }
    $cookies = $rememberBrowser.Cookies.GetCookies([uri]$base)
    $ownerCookie = $cookies['gs_owner_remember']
    $customerCookie = $cookies['gs_customer_remember']
    Assert ($null -ne $ownerCookie -and $null -ne $customerCookie) 'Remember cookies were not set'
    Assert ($ownerCookie.HttpOnly -and $customerCookie.HttpOnly) 'Remember cookies must be HttpOnly'
    Assert ($ownerCookie.Expires -gt (Get-Date).AddDays(29) -and $customerCookie.Expires -gt (Get-Date).AddDays(29)) 'Remember cookies do not have an expiry'
    $script:rememberOwnerCookie = $ownerCookie.Value
    $script:rememberCustomerCookie = $customerCookie.Value
} | Out-Null
Step 'Customer email cannot register an owner account' {
    $fresh = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $denied = $false
    try { $null = Send 'POST' '/api/register' $fresh @{ shopName = 'Test'; email = "remember-$stamp@example.com"; password = $password } } catch { $denied = [int]$_.Exception.Response.StatusCode -eq 409 }
    Assert $denied 'Customer email was accepted for an owner account'
    $denied = $false
    try { $null = Send 'POST' '/api/login' $fresh @{ email = "remember-$stamp@example.com"; password = $password } } catch { $denied = [int]$_.Exception.Response.StatusCode -eq 409 }
    Assert $denied 'Owner sign-in did not say this is a customer account (409)'
} | Out-Null
Step 'Both remembered accounts survive a new browser session' {
    $script:reopened = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $reopened.Cookies.Add([uri]$base, (New-Object System.Net.Cookie('gs_owner_remember', $rememberOwnerCookie, '/')))
    $reopened.Cookies.Add([uri]$base, (New-Object System.Net.Cookie('gs_customer_remember', $rememberCustomerCookie, '/')))
    Assert ((Send 'GET' '/api/owner/me' $reopened $null).shopName) 'Owner session was not restored'
    Assert ((Send 'GET' '/api/customer/me' $reopened $null).name -eq 'Remember test') 'Customer session was not restored'
} | Out-Null
Step 'Signing out revokes only the selected remembered account' {
    $null = Send 'POST' '/api/logout' $reopened $null
    Assert ((Send 'GET' '/api/customer/me' $reopened $null).name -eq 'Remember test') 'Owner sign-out affected the customer'
    $stale = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $stale.Cookies.Add([uri]$base, (New-Object System.Net.Cookie('gs_owner_remember', $rememberOwnerCookie, '/')))
    $unauthorized = $false
    try { $null = Send 'GET' '/api/owner/me' $stale $null } catch { $unauthorized = [int]$_.Exception.Response.StatusCode -eq 401 }
    Assert $unauthorized 'A signed-out owner token still works'
    $null = Send 'POST' '/api/customer/logout' $reopened $null
    $stale = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $stale.Cookies.Add([uri]$base, (New-Object System.Net.Cookie('gs_customer_remember', $rememberCustomerCookie, '/')))
    $unauthorized = $false
    try { $null = Send 'GET' '/api/customer/me' $stale $null } catch { $unauthorized = [int]$_.Exception.Response.StatusCode -eq 401 }
    Assert $unauthorized 'A signed-out customer token still works'
} | Out-Null
Step 'Account types cannot use each other''s remembered access' {
    $onlyCustomer = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $null = Send 'POST' '/api/customer/login' $onlyCustomer @{ email = "remember-$stamp@example.com"; password = $password; rememberMe = $true }
    $unauthorized = $false
    try { $null = Send 'GET' '/api/owner/me' $onlyCustomer $null } catch { $unauthorized = [int]$_.Exception.Response.StatusCode -eq 401 }
    Assert $unauthorized 'Customer access granted owner permissions'
    $null = Send 'POST' '/api/customer/logout' $onlyCustomer $null
    $onlyOwner = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $null = Send 'POST' '/api/login' $onlyOwner @{ email = $email; password = $password; rememberMe = $true }
    $unauthorized = $false
    try { $null = Send 'GET' '/api/customer/me' $onlyOwner $null } catch { $unauthorized = [int]$_.Exception.Response.StatusCode -eq 401 }
    Assert $unauthorized 'Owner access granted customer permissions'
    $null = Send 'POST' '/api/logout' $onlyOwner $null
} | Out-Null
Step 'A new shop has no unread booking notifications' {
    $notes = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 0) 'Unexpected owner notification before any booking'
} | Out-Null

# Smallest valid JPEG header; the server only checks the first two bytes.
$photo = 'data:image/jpeg;base64,' + [Convert]::ToBase64String([byte[]](0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10))
# Two days ahead: the server checks deadlines in the shop's time zone (APP_TIME_ZONE), which can differ from this PC.
$deadline = (Get-Date).AddDays(2).ToString('yyyy-MM-ddTHH:mm', $invariant)
$itemId = $null
Step 'Owner adds a food item' {
    $r = Send 'POST' '/api/owner/items' $owner @{ name = "Self-test bread $stamp"; quantity = 5; originalPrice = 900; salePrice = 600; deadline = $deadline; photo = $photo }
    Set-Variable -Name itemId -Value $r.id -Scope Script
    "item id: $($r.id)"
} | Out-Null
Step 'Customers can see the food item' {
    $items = @(Send 'GET' '/api/items' $customer $null)
    Assert (@($items | Where-Object { $_.id -eq $itemId }).Count -eq 1) "Item $itemId is not in /api/items"
    Assert ((@($items | Where-Object { $_.id -eq $itemId })[0].shopName) -eq "Self-test shop $stamp") 'Food listing does not include its shop name'
} | Out-Null
Step 'A signed-out visitor cannot reserve' {
    $guest = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    $unauthorized = $false
    try { $null = Send 'POST' '/api/bookings' $guest @{ itemId = $itemId; quantity = 1 } } catch { $unauthorized = [int]$_.Exception.Response.StatusCode -eq 401 }
    Assert $unauthorized 'A signed-out visitor could reserve food'
} | Out-Null
Step 'Customer creates an account' {
    $r = Send 'POST' '/api/customer/register' $customer @{ name = 'Self Test'; email = $customerEmail; password = $password }
    Assert ($r.name -eq 'Self Test') 'No customer name in the answer'
} | Out-Null
Step 'Signed-in customer goes straight to the app view' {
    foreach ($path in '/', '/user/index.html', '/user/app/index.html') {
        Assert ((Page $path $customer).Content -match 'customer-role') "$path did not open the app view"
    }
} | Out-Null
Step 'Signed-in owner can open the owner app view' {
    Assert ((Page '/user/app/index.html?role=owner' $owner).Content -match 'customer-role') 'The owner app view did not open'
} | Out-Null
Step 'Signed-in customer books 2 of the item with no extra details' {
    $r = Send 'POST' '/api/bookings' $customer @{ itemId = $itemId; quantity = 2 }
    Assert ($r.totalPrice -eq 1200) "Total price is $($r.totalPrice), expected 1200"
    Assert ($r.status -eq 'REQUESTED') "Status is $($r.status), expected REQUESTED"
    "booking id: $($r.id), total: $($r.totalPrice)"
} | Out-Null
Step 'Owner receives the new booking notification' {
    $notes = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 1) 'Expected one unread booking for the shop owner'
} | Out-Null
Step 'Stock went down from 5 to 3' {
    $mine = @(Send 'GET' '/api/owner/items' $owner $null) | Where-Object { $_.id -eq $itemId }
    Assert ($mine.quantity -eq 3) "Quantity is $($mine.quantity), expected 3"
} | Out-Null
Step 'Customer sees the booking in My bookings' {
    $list = @(Send 'GET' '/api/my-bookings' $customer $null)
    Assert ($list.Count -ge 1) 'My bookings is empty'
} | Out-Null
$bookingId = $null
Step 'Owner sees the booking' {
    $list = @(Send 'GET' '/api/owner/bookings' $owner $null)
    Assert ($list.Count -ge 1) 'Owner booking list is empty'
    Assert ($list[0].customerName -eq 'Self Test') "Owner sees customer name '$($list[0].customerName)', expected the account name"
    Set-Variable -Name bookingId -Value $list[0].id -Scope Script
} | Out-Null
Step 'A new booking does not count as an unread status update' {
    $notes = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 0) 'A booking without a status update showed a notification'
} | Out-Null
Step 'Owner marks the booking as picked up' {
    Send 'POST' "/api/owner/bookings/$bookingId/pickup" $owner $null | Out-Null
    $status = (@(Send 'GET' '/api/owner/bookings' $owner $null) | Where-Object { $_.id -eq $bookingId }).status
    Assert ($status -eq 'PICKED_UP') "Status is $status, expected PICKED_UP"
} | Out-Null
Step 'Unread notifications count new status changes without duplicates' {
    $first = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($first).Count -eq 1) 'Expected one unread update after pickup'
    $firstId = @($first)[0].id
    Send 'POST' "/api/owner/bookings/$bookingId/pickup" $owner $null | Out-Null
    $stillOne = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($stillOne).Count -eq 1) 'Repeated pickup made a duplicate notification'
    $second = Send 'POST' '/api/bookings' $customer @{ itemId = $itemId; quantity = 1 }
    Send 'POST' "/api/owner/bookings/$($second.id)/pickup" $owner $null | Out-Null
    $both = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($both).Count -eq 2) 'Expected two unread status updates'
    $stranger = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/my-bookings/notifications/read' $stranger @{ ids = @($firstId) } | Out-Null
    $afterStranger = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($afterStranger).Count -eq 2) 'Another session marked this customer update as read'
    Send 'POST' '/api/my-bookings/notifications/read' $customer @{ ids = @($firstId) } | Out-Null
    $remaining = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($remaining).Count -eq 1 -and @($remaining)[0].bookingId -eq $second.id) 'An update that was not viewed was incorrectly marked read'
    Send 'POST' '/api/my-bookings/notifications/read' $customer @{ ids = @(@($remaining)[0].id) } | Out-Null
    $none = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($none).Count -eq 0) 'Viewed updates remained unread'
} | Out-Null
Step 'Owner notifications count bookings and remain private to each shop' {
    $notes = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 2) 'Expected two unread bookings for the owner'
    $firstId = @($notes)[0].id
    $otherOwner = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/register' $otherOwner @{ shopName = "Other test shop $stamp"; email = "other-shop-$stamp@example.com"; password = $password } | Out-Null
    $otherNotes = @(Send 'GET' '/api/owner/bookings/notifications' $otherOwner $null) | Where-Object { $null -ne $_ }
    Assert (@($otherNotes).Count -eq 0) 'Another shop can see these booking notifications'
    Send 'POST' '/api/owner/bookings/notifications/read' $otherOwner @{ ids = @($firstId) } | Out-Null
    $unchanged = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($unchanged).Count -eq 2) 'Another shop marked a booking notification as read'
    Send 'POST' '/api/owner/bookings/notifications/read' $owner @{ ids = @($firstId) } | Out-Null
    $remaining = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($remaining).Count -eq 1) 'Marking one notification read did not preserve the other'
    $freshOwner = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/login' $freshOwner @{ email = $email; password = $password } | Out-Null
    $afterLogin = @(Send 'GET' '/api/owner/bookings/notifications' $freshOwner $null) | Where-Object { $null -ne $_ }
    Assert (@($afterLogin).Count -eq 1 -and @($afterLogin)[0].id -eq @($remaining)[0].id) 'Owner read status did not persist after signing in'
    Send 'POST' '/api/owner/bookings/notifications/read' $freshOwner @{ ids = @(@($afterLogin)[0].id) } | Out-Null
    $none = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($none).Count -eq 0) 'Owner notifications did not clear after viewing'
    $bookings = @(Send 'GET' '/api/owner/bookings' $owner $null)
    Assert (@($bookings | Where-Object { $_.id -eq $bookingId }).Count -eq 1) 'Marking a notification read removed its booking'
} | Out-Null
Step 'Customer history keeps the picked-up booking and details' {
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($null -ne $history) 'Picked-up booking is missing from customer history'
    Assert ($history.status -eq 'PICKED_UP') 'Customer history did not show the picked-up status'
    Assert ($history.foodName -eq "Self-test bread $stamp") 'Product name is missing'
    Assert ($history.shopName -eq "Self-test shop $stamp") 'Shop name is missing'
    Assert ($history.quantity -eq 2 -and $history.salePrice -eq 600 -and $history.totalPrice -eq 1200) 'Quantity or saved price is wrong'
    Assert ($null -ne $history.bookedAt) 'Order date is missing'
} | Out-Null
Step 'Owner sign-in and sign-out keep customer history in the same browser' {
    Send 'POST' '/api/login' $customer @{ email = $email; password = $password } | Out-Null
    $ownerList = @(Send 'GET' '/api/owner/bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($ownerList.status -eq 'PICKED_UP') 'Owner cannot see the completed status in the same browser'
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Owner sign-in lost the customer history'
    Send 'POST' '/api/logout' $customer $null | Out-Null
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Owner sign-out lost the customer history'
} | Out-Null
Step 'Customer account keeps history after signing in again' {
    Send 'POST' '/api/login' $customer @{ email = $email; password = $password } | Out-Null
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Owner sign-in lost the customer account history'
    Send 'POST' '/api/logout' $customer $null | Out-Null
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Owner sign-out lost the customer account history'
    $fresh = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/customer/login' $fresh @{ email = $customerEmail; password = $password } | Out-Null
    $history = @(Send 'GET' '/api/my-bookings' $fresh $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Customer login did not restore completed history'
    $notes = @(Send 'GET' '/api/my-bookings/notifications' $fresh $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 0) 'Read notifications reappeared after signing in again'
} | Out-Null
Step 'Account notifications persist across sign-ins and remain private' {
    $accountBooking = Send 'POST' '/api/bookings' $customer @{ itemId = $itemId; quantity = 1 }
    $ownerNotes = @(Send 'GET' '/api/owner/bookings/notifications' $owner $null) | Where-Object { $null -ne $_ }
    Assert (@($ownerNotes).Count -eq 1 -and @($ownerNotes)[0].bookingId -eq $accountBooking.id) 'A later booking did not create a new owner notification'
    Send 'POST' "/api/owner/bookings/$($accountBooking.id)/pickup" $owner $null | Out-Null
    $notes = @(Send 'GET' '/api/my-bookings/notifications' $customer $null) | Where-Object { $null -ne $_ }
    Assert (@($notes).Count -eq 1) 'Expected one unread account update'
    $notificationId = @($notes)[0].id
    $other = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/customer/register' $other @{ name = 'Other Test Customer'; email = "other-$stamp@example.com"; password = $password } | Out-Null
    $otherNotes = @(Send 'GET' '/api/my-bookings/notifications' $other $null) | Where-Object { $null -ne $_ }
    Assert (@($otherNotes).Count -eq 0) 'Another customer can see this update'
    Send 'POST' '/api/my-bookings/notifications/read' $other @{ ids = @($notificationId) } | Out-Null
    Send 'POST' '/api/customer/logout' $customer $null | Out-Null
    $fresh = New-Object Microsoft.PowerShell.Commands.WebRequestSession
    Send 'POST' '/api/customer/login' $fresh @{ email = "customer-$stamp@example.com"; password = $password } | Out-Null
    $stillUnread = @(Send 'GET' '/api/my-bookings/notifications' $fresh $null) | Where-Object { $null -ne $_ }
    Assert (@($stillUnread).Count -eq 1 -and @($stillUnread)[0].id -eq $notificationId) 'Unread update was lost or marked read by another customer'
    Send 'POST' '/api/my-bookings/notifications/read' $fresh @{ ids = @($notificationId) } | Out-Null
    Send 'POST' '/api/customer/logout' $fresh $null | Out-Null
    Send 'POST' '/api/customer/login' $fresh @{ email = "customer-$stamp@example.com"; password = $password } | Out-Null
    $afterRead = @(Send 'GET' '/api/my-bookings/notifications' $fresh $null) | Where-Object { $null -ne $_ }
    Assert (@($afterRead).Count -eq 0) 'Read update reappeared after signing in'
    $history = @(Send 'GET' '/api/my-bookings' $fresh $null) | Where-Object { $_.id -eq $accountBooking.id }
    Assert ($history.status -eq 'PICKED_UP') 'Marking an update read removed its booking'
    Send 'POST' '/api/customer/login' $customer @{ email = "customer-$stamp@example.com"; password = $password } | Out-Null
} | Out-Null
Step 'Owner deletes the test item (cleanup)' {
    Send 'DELETE' "/api/owner/items/$itemId" $owner $null | Out-Null
} | Out-Null
Step 'Completed booking stays visible after the item is removed' {
    $history = @(Send 'GET' '/api/my-bookings' $customer $null) | Where-Object { $_.id -eq $bookingId }
    Assert ($history.status -eq 'PICKED_UP') 'Completed booking disappeared after item removal'
} | Out-Null

Write-Host ''
if ($script:failed -eq 0) {
    Write-Host "  ALL $($script:passed) CHECKS PASSED. Database, Java and pages work together." -ForegroundColor Green
} else {
    Write-Host "  $($script:failed) CHECK(S) FAILED, $($script:passed) passed." -ForegroundColor Red
    Write-Host '  Copy everything in this window and paste it to Codex.' -ForegroundColor Yellow
    Write-Host '  Also copy the end of backend\logs\server.log (the server log).' -ForegroundColor Yellow
}
Write-Host ''
if ($script:failed -gt 0) { exit 1 }
