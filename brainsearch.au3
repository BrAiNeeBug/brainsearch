#Region ;**** Directives created by AutoIt3Wrapper_GUI ****
#AutoIt3Wrapper_Icon=bs_ico.ico
#EndRegion ;**** Directives created by AutoIt3Wrapper_GUI ****
#NoTrayIcon
#include <Crypt.au3>
#include <Math.au3>
#include <FTPEx.au3>
#include <TrayConstants.au3>
#include <Color.au3>
#include <GUIConstantsEx.au3>
#include <EditConstants.au3>
; BrAiNSearch v0.6 - tiny web crawler + search engine in one script
; Tray icon = admin menu, web UI = search, one hidden crawler child process (no tray icon)
; Seeds: seeds.txt (one URL per line). Web UI: http://127.0.0.1:8080/  (see brainsearch.ini)
; Safety: GET only, only ports 80/443, only public IPs (also after redirects), no query strings by default,
;         robots.txt incl. Crawl-delay, max 1 request per host every HostDelayMs

if not FileExists(@ScriptDir & "\bsfiles") Then
	DirCreate(@ScriptDir & "\bsfiles")
	EndIf
Global Const $bsfiles_path = @ScriptDir & "\bsfiles"
Global Const $INI = $bsfiles_path & "\brainsearch.ini"
Global Const $DB = $bsfiles_path & "\brainsearch.db"
Global Const $EXPORT = $bsfiles_path & "\brain.tsv"
Global Const $SEEDS = $bsfiles_path & "\seeds.txt"
Global Const $STATUS = $bsfiles_path & "\status.txt"
Global Const $PAUSEFLAG = $bsfiles_path & "\pause.flag"
Global Const $HMAX = 100000
Global $dDom = ObjCreate("Scripting.Dictionary")
Global Const $UA = "BrAiNSearch/0.6 (hobby crawler)"

Global $oErr = ObjEvent("AutoIt.Error", "_ComErr")
Global $oHttp
Global $dHash = ObjCreate("Scripting.Dictionary")
Global $dSeen = ObjCreate("Scripting.Dictionary")
Global $dHost = ObjCreate("Scripting.Dictionary")
Global $dIp = ObjCreate("Scripting.Dictionary")
Global $dRobots = ObjCreate("Scripting.Dictionary")
Global $dQ = ObjCreate("Scripting.Dictionary")
Global $dCount = ObjCreate("Scripting.Dictionary")
Global $dInRing = ObjCreate("Scripting.Dictionary")
Global $dLast = ObjCreate("Scripting.Dictionary")
Global $aHR[$HMAX]
Global $iHH = 0, $iHT = 0
Global $sBody = "", $sFinal = "", $sHash = "", $sLoc = "", $sReseed = ""
Global $iFetched = 0
Global $iPid = 0
Global $aLines[1] = [""]
Global $iCacheSize = -1
Global $iParentPid = 0
Global $bPaused = False, $bStopped = False
Global $idOpen, $idPause, $idStop, $idExit, $idExport, $idAuto
Global Const $RUNKEY = "HKCU\Software\Microsoft\Windows\CurrentVersion\Run"
Global $sBind, $iPort, $iMaxHost, $iDelay, $iTimeout, $bAllowQuery
Global $iExportMin, $sUploadDir, $sFtpHost, $iFtpPort, $sFtpUser, $sFtpPass, $sFtpPath
Global $sUploadState = "no export yet"
Global $bWeb, $iListen = -1, $idOptions

_LoadConfig()

If $CmdLine[0] >= 2 And $CmdLine[1] = "/crawler" Then
    _CrawlerMain(Int($CmdLine[2]))
Else
    _ServerMain()
EndIf

Exit


; ---------------------------------------------------------------- config

Func _LoadConfig()
    If Not FileExists($INI) Then
        IniWrite($INI, "cfg", "Bind", "127.0.0.1")
        IniWrite($INI, "cfg", "Port", "8080")
        IniWrite($INI, "cfg", "MaxPagesPerHost", "30")
        IniWrite($INI, "cfg", "HostDelayMs", "2000")
        IniWrite($INI, "cfg", "TimeoutMs", "5000")
        IniWrite($INI, "cfg", "AllowQuery", "0")
    EndIf
    If Not FileExists($SEEDS) Then
        FileWrite($SEEDS, "https://en.wikipedia.org/wiki/Main_Page" & @CRLF & "https://de.wikipedia.org/wiki/Wikipedia:Hauptseite" & @CRLF & "https://www.heise.de/" & @CRLF & "https://hackaday.com/" & @CRLF & "https://www.tagesschau.de/" & @CRLF & "https://news.ycombinator.com/" & @CRLF)
    EndIf
    $sBind = IniRead($INI, "cfg", "Bind", "127.0.0.1")
    $iPort = Int(IniRead($INI, "cfg", "Port", "8080"))
    $iMaxHost = Int(IniRead($INI, "cfg", "MaxPagesPerHost", "30"))
    $iDelay = Int(IniRead($INI, "cfg", "HostDelayMs", "2000"))
    $iTimeout = Int(IniRead($INI, "cfg", "TimeoutMs", "5000"))
    $bAllowQuery = (Int(IniRead($INI, "cfg", "AllowQuery", "0")) = 1)

    $iExportMin = Int(_Cfg("ExportEveryMin", "60")) ; 0 = off
    $sUploadDir = _Cfg("UploadDir", "")             ; e.g. \\server\www\search
    $sFtpHost = _Cfg("FtpHost", "")
    $iFtpPort = Int(_Cfg("FtpPort", "21"))
    $sFtpUser = _Cfg("FtpUser", "")
    $sFtpPass = _Cfg("FtpPass", "")
    $sFtpPath = _Cfg("FtpPath", "/brain.tsv")
    $bWeb = (_Cfg("WebServer", "1") = "1")
    ; switched off targets keep their settings in the ini
    If _Cfg("UploadDirOn", String(Int($sUploadDir <> ""))) <> "1" Then $sUploadDir = ""
    If _Cfg("FtpOn", String(Int($sFtpHost <> ""))) <> "1" Then $sFtpHost = ""
EndFunc

; reads a key and adds it to the ini if missing
Func _Cfg($sKey, $sDefault)
    Local $s = IniRead($INI, "cfg", $sKey, "<missing>")
    If $s <> "<missing>" Then Return $s
    IniWrite($INI, "cfg", $sKey, $sDefault)
    Return $sDefault
EndFunc

Func _ComErr($oE)
EndFunc


; ---------------------------------------------------------------- crawler main loop

Func _CrawlerMain($iParent)
    $iParentPid = $iParent
    TCPStartup()
    _Crypt_Startup()
    $oHttp = ObjCreate("WinHttp.WinHttpRequest.5.1")
    $oHttp.SetTimeouts(5000, $iTimeout, 10000, 15000)
    $oHttp.SetAutoLogonPolicy(2)
    _LoadDb()
    _SeedAll()

    Local $sHost, $tStatus = TimerInit()

    While 1
        _Gate()
        $sHost = _NextHost()

        If $sHost <> "" Then
            _Process(_PopUrl($sHost))
            If $dQ.Exists($sHost) Then
                If $dQ.Item($sHost) <> "" Then _RingAdd($sHost)
            EndIf
        ElseIf $iHT = $iHH Then
            Sleep(5000)
            $dCount.RemoveAll()
            $dSeen.RemoveAll()
            _SeedAll()
        Else
            Sleep(200)
        EndIf

        If TimerDiff($tStatus) > 5000 Then
            _WriteStatus()
            $tStatus = TimerInit()
        EndIf
    WEnd
EndFunc

Func _Gate()
    While 1
        If Not ProcessExists($iParentPid) Then Exit
        If Not FileExists($PAUSEFLAG) Then ExitLoop
        Sleep(300)
    WEnd
EndFunc

Func _WriteStatus()
    Local $h = FileOpen($STATUS, 2)
    FileWrite($h, ($iHT - $iHH) & "|" & $iFetched)
    FileClose($h)
EndFunc

Func _LoadDb()
    Local $h = FileOpen($DB, 256)
    If $h = -1 Then Return
    Local $a = StringSplit(FileRead($h), @LF, 2)
    FileClose($h)

    Local $i, $f, $sDom, $sHost, $sOut, $dTmp = ObjCreate("Scripting.Dictionary"), $iPend = 0
    For $i = 0 To UBound($a) - 1
        $f = StringSplit($a[$i], @TAB, 2)
        If UBound($f) < 6 Then ContinueLoop
        $sHost = _HostOf($f[3])
        If Not _IsAllowedHost($sHost) Then ContinueLoop
        $sDom = _MainDomain($sHost)
        $dDom.Item($sDom) = 1
        $dHash.Item($f[0]) = 1
        $dSeen.Item($f[3]) = 1
        $dSeen.Item("https://" & $sDom & "/") = 1
    Next

    ; resume with domains which are linked but not stored yet (newest first)
    For $i = UBound($a) - 1 To 0 Step -1
        If $iPend >= 5000 Then ExitLoop
        $f = StringSplit($a[$i], @TAB, 2)
        If UBound($f) < 7 Then ContinueLoop
        For $sOut In StringSplit($f[6], ",", 2)
            If $sOut = "" Or $dDom.Exists($sOut) Or $dTmp.Exists($sOut) Then ContinueLoop
            $dTmp.Item($sOut) = 1
            $sReseed &= "https://" & $sOut & "/" & @LF
            $iPend += 1
        Next
    Next
EndFunc

Func _SeedAll()
    Local $a = StringSplit(StringStripCR(FileRead($SEEDS)), @LF, 2), $i, $s
    For $i = 0 To UBound($a) - 1
        $s = StringStripWS($a[$i], 3)
        If StringRegExp($s, "(?i)^https?://") Then _Enqueue($s, True)
    Next

    $a = StringSplit($sReseed, @LF, 2)
    For $i = 0 To UBound($a) - 1
        If $a[$i] <> "" Then _Enqueue($a[$i], True)
    Next
EndFunc


; ---------------------------------------------------------------- frontier (one queue per host, round-robin over hosts)

Func _Enqueue($sUrl, $bForce = False)
    Local $sHost = _HostOf($sUrl)
    If $sHost = "" Or Not _IsAllowedHost($sHost) Then Return
    If Not $bForce And ($dSeen.Exists($sUrl) Or $dDom.Exists(_MainDomain($sHost))) Then Return

    Local $iCnt = 0
    If $dCount.Exists($sHost) Then $iCnt = $dCount.Item($sHost)
    If $iCnt >= $iMaxHost Then Return

    If $dSeen.Count > 300000 Then $dSeen.RemoveAll()
    If $dCount.Count > 200000 Then $dCount.RemoveAll()

    Local $sOld = ""
    If $dQ.Exists($sHost) Then $sOld = $dQ.Item($sHost)

    $dCount.Item($sHost) = $iCnt + 1
    $dSeen.Item($sUrl) = 1
    $dQ.Item($sHost) = $sOld & $sUrl & @LF
    _RingAdd($sHost)
EndFunc

Func _RingAdd($sHost)
    If $dInRing.Exists($sHost) Then
        If $dInRing.Item($sHost) = 1 Then Return
    EndIf
    If $iHT - $iHH >= $HMAX Then Return
    $dInRing.Item($sHost) = 1
    $aHR[Mod($iHT, $HMAX)] = $sHost
    $iHT += 1
EndFunc

Func _NextHost()
    Local $n = $iHT - $iHH, $i, $sHost
    For $i = 1 To $n
        $sHost = $aHR[Mod($iHH, $HMAX)]
        $iHH += 1
        $dInRing.Item($sHost) = 0

        If Not $dQ.Exists($sHost) Then ContinueLoop
        If $dQ.Item($sHost) = "" Then
            $dQ.Remove($sHost)
            ContinueLoop
        EndIf

        If _HostReady($sHost) Then Return $sHost
        _RingAdd($sHost)
    Next
    Return ""
EndFunc

Func _PopUrl($sHost)
    Local $s = $dQ.Item($sHost)
    Local $p = StringInStr($s, @LF)
    $dQ.Item($sHost) = StringTrimLeft($s, $p)
    Return StringLeft($s, $p - 1)
EndFunc

Func _HostReady($sHost)
    If Not $dLast.Exists($sHost) Then Return True
    Return TimerDiff($dLast.Item($sHost)) >= _HostDelay($sHost)
EndFunc

Func _WaitHost($sHost)
    While Not _HostReady($sHost)
        Sleep(100)
    WEnd
EndFunc

Func _HostDelay($sHost)
    Local $iD = $iDelay
    Local $m = StringRegExp(_RobotsRules($sHost), "(?m)^C\|(\d+)", 1)
    If Not @error Then $iD = _Min(_Max($iD, Int($m[0]) * 1000), 30000)
    Return $iD
EndFunc

Func _HostOf($sUrl)
    Local $m = StringRegExp($sUrl, "^(?i)https?://([^/:?#@]+)", 1)
    If @error Then Return ""
    Return StringLower($m[0])
EndFunc

; GitHub Pages: crawl only the apex github.io site, not tenant subdomains.
Func _IsAllowedHost($sHost)
    If $sHost = "" Then Return False
    If StringRegExp($sHost, "(?i)\.github\.io$") And $sHost <> "www.github.io" Then Return False
    Return True
EndFunc


; ---------------------------------------------------------------- main domain

; www.google.de -> google.de, mail.bbc.co.uk -> bbc.co.uk, GitHub Pages subdomains are excluded
Func _MainDomain($sHost)
    $sHost = StringRegExpReplace(StringLower($sHost), "\.$", "")
    If StringRegExp($sHost, "^[\d.]+$") Then Return $sHost
    If StringRegExp($sHost, "(?i)(^|\.)github\.io$") Then Return "github.io"
    Local $a = StringSplit($sHost, ".", 2), $n = UBound($a), $iKeep = 2
    If $n <= 2 Then Return $sHost
    If StringRegExp($sHost, "\.(co|com|org|net|ac|gov|edu)\.[a-z]{2}$") Then $iKeep = 3
    If StringRegExp($sHost, "\.(github\.io|gitlab\.io|blogspot\.com|wordpress\.com|netlify\.app|vercel\.app|pages\.dev|web\.app)$") Then $iKeep = 3

    Local $s = $a[$n - 1], $i
    For $i = 2 To _Min($iKeep, $n)
        $s = $a[$n - $i] & "." & $s
    Next
    Return $s
EndFunc

; bot checks, captchas, error and redirect pages
Func _IsJunk($sTitle)
    Return StringRegExp($sTitle, "(?i)^\s*(just a moment|checking your browser|attention required|access denied|are you a robot|are you human|verify(ing)? (you|that)|security check|please wait|one moment|redirecting|before you continue|bevor (du|sie)|(error )?(401|403|404|429|500|502|503)\b|page not found|forbidden|captcha|log ?in$|sign ?in$)")
EndFunc


; ---------------------------------------------------------------- fetching

Func _Process($sUrl)
    Local $bWww = False
    If Not _Fetch($sUrl) Then
        ; bare domain does not answer: try www, then plain http
        Local $m = StringRegExp($sUrl, "^https://([^/]+)/$", 1)
        If @error Then Return
        If $m[0] <> _MainDomain($m[0]) Then Return
        If _Fetch("https://www." & $m[0] & "/") Then
            $bWww = True
        ElseIf Not _Fetch("http://" & $m[0] & "/") Then
            Return
        EndIf
    EndIf
    $iFetched += 1

    Local $sMeta = "", $m2 = StringRegExp($sBody, '(?i)<meta[^>]+name\s*=\s*["'']robots["''][^>]*content\s*=\s*["'']([^"'']*)', 1)
    If Not @error Then $sMeta = StringLower($m2[0])

    If Not StringInStr($sMeta, "noindex") Then _Store($sUrl, $bWww)
    If Not StringInStr($sMeta, "nofollow") Then _Links($sUrl)
EndFunc

; one GET, redirects are NOT followed automatically (checked manually in _Fetch)
Func _Req($sUrl)
    $sLoc = ""
    Local $sHost = _HostOf($sUrl)

    $oHttp.Open("GET", $sUrl, False)
    If @error Then Return 0
    $oHttp.Option(6) = False
    $oHttp.SetRequestHeader("User-Agent", $UA)
    $oHttp.Send()
    Local $iErr = @error
    $dLast.Item($sHost) = TimerInit()
    If $iErr Then Return 0

    Local $iStatus = $oHttp.Status
    If $iStatus >= 300 And $iStatus < 400 Then
        $sLoc = $oHttp.GetResponseHeader("Location")
        If @error Then $sLoc = ""
    EndIf
    Return $iStatus
EndFunc

Func _Fetch($sUrl)
    $sBody = ""
    $sFinal = $sUrl

    Local $sCur = $sUrl, $iHop, $iStatus, $sHost
    For $iHop = 0 To 5
        $sHost = _SafeUrl($sCur)
        If $sHost = "" Then Return False
        If Not _RobotsOk($sCur) Then Return False
        _WaitHost($sHost)

        $iStatus = _Req($sCur)
        If $iStatus = 301 Or $iStatus = 302 Or $iStatus = 303 Or $iStatus = 307 Or $iStatus = 308 Then
            If $sLoc = "" Then Return False
            $sCur = _Abs($sCur, $sLoc)
            If $sCur = "" Then Return False
            If $dSeen.Exists($sCur) And Not StringRegExp($sCur, "^https?://[^/]+/$") Then Return False
            $dSeen.Item($sCur) = 1
            ContinueLoop
        EndIf
        If $iStatus <> 200 Then Return False

        Local $sType = $oHttp.GetResponseHeader("Content-Type")
        If @error Or Not StringInStr($sType, "html") Then Return False

        Local $b = $oHttp.ResponseBody
        If @error Then Return False
        If BinaryLen($b) = 0 Or BinaryLen($b) > 3000000 Then Return False

        $sHash = StringTrimLeft(_Crypt_HashData($b, $CALG_MD5), 2)
        $sBody = BinaryToString($b, 4)
        $sFinal = $sCur
        Return True
    Next
    Return False
EndFunc

; one entry per main domain, only taken from its start page
Func _Store($sUrl, $bWww)
    Local $sDom = _MainDomain(_HostOf($sUrl))
    If $dDom.Exists($sDom) Or $dHash.Exists($sHash) Then Return
    If Not StringRegExp($sUrl, "^https?://(www\.)?\Q" & $sDom & "\E/?$") Then Return
    If _MainDomain(_HostOf($sFinal)) <> $sDom Then Return
    If StringRegExp(_HostOf($sFinal), "^(consent|accounts?|login|auth|sso)\.") Then Return

    Local $sTitle = "", $sDesc = ""
    Local $m = StringRegExp($sBody, "(?is)<title[^>]*>(.*?)</title>", 1)
    If Not @error Then $sTitle = _Clean($m[0], 120)
    If _IsJunk($sTitle) Then Return

    $m = StringRegExp($sBody, '(?is)<meta[^>]+name\s*=\s*["'']description["''][^>]*content\s*=\s*["'']([^"'']*)', 1)
    If Not @error Then $sDesc = _Clean($m[0], 160)

    Local $sSave = StringLeft($sFinal, StringInStr($sFinal, "://") + 2) & $sDom & "/"
    If $bWww Then $sSave = "https://www." & $sDom & "/"
    Local $aHost = StringSplit(_HostInfo($sFinal), "|", 2)

    Local $h = FileOpen($DB, 1 + 256)
    If $h = -1 Then Return
    FileWrite($h, $sHash & @TAB & $aHost[0] & @TAB & $aHost[1] & @TAB & $sSave & @TAB & $sTitle & @TAB & $sDesc & @TAB & _OutHosts() & @LF)
    FileClose($h)
    $dHash.Item($sHash) = 1
    $dDom.Item($sDom) = 1
EndFunc

; comma separated list of other main domains this page links to (for ranking)
Func _OutHosts()
    Local $a = StringRegExp($sBody, '(?is)<a\s[^>]*?href\s*=\s*["'']\s*(?:https?:)?//([a-z0-9\-]+(?:\.[a-z0-9\-]+)+)(?=[:/"''?#])', 3)
    If @error Then Return ""

    Local $sOwn = _MainDomain(_HostOf($sFinal)), $sList = "", $sHost, $i, $n = 0
    Local $dOut = ObjCreate("Scripting.Dictionary")
    For $i = 0 To UBound($a) - 1
        $sHost = _MainDomain($a[$i])
        If $sHost = $sOwn Or $dOut.Exists($sHost) Then ContinueLoop
        $dOut.Item($sHost) = 1
        $sList &= "," & $sHost
        $n += 1
        If $n >= 100 Then ExitLoop
    Next
    Return StringTrimLeft($sList, 1)
EndFunc

; only start pages of other domains are queued, subpages are ignored
Func _Links($sUrl)
    Local $sOwn = _MainDomain(_HostOf($sUrl))
    _Enqueue("https://" & $sOwn & "/")

    For $sDom In StringSplit(_OutHosts(), ",", 2)
        If $sDom = "" Or StringRegExp($sDom, "^[\d.]+$") Then ContinueLoop
        _Enqueue("https://" & $sDom & "/")
    Next
EndFunc

Func _Abs($sBase, $sHref)
    $sHref = StringStripWS(StringRegExpReplace($sHref, "#.*$", ""), 3)
    If $sHref = "" Then Return ""
    If StringRegExp($sHref, "(?i)^(javascript|mailto|tel|data|ftp|file|sms|whatsapp):") Then Return ""
    If StringRegExp($sHref, "(?i)\.(jpe?g|png|gif|svg|webp|ico|css|js|pdf|zip|rar|7z|gz|exe|mp[34]|avi|mkv|woff2?|ttf|xml|json)(\?.*)?$") Then Return ""

    Local $m = StringRegExp($sBase, "^(https?://[^/?#]+)([^?#]*)", 1)
    If @error Then Return ""
    Local $sOrigin = $m[0], $sPath = "/"
    If UBound($m) > 1 And $m[1] <> "" Then $sPath = $m[1]
    Local $sDir = StringRegExpReplace($sPath, "[^/]*$", "")

    Local $sFull
    If StringRegExp($sHref, "(?i)^https?://") Then
        $sFull = $sHref
    ElseIf StringLeft($sHref, 2) = "//" Then
        $sFull = StringLeft($sBase, StringInStr($sBase, ":")) & $sHref
    ElseIf StringLeft($sHref, 1) = "/" Then
        $sFull = $sOrigin & $sHref
    ElseIf StringLeft($sHref, 1) = "?" Then
        $sFull = $sOrigin & $sPath & $sHref
    Else
        $sFull = $sOrigin & $sDir & $sHref
    EndIf

    $m = StringRegExp($sFull, "^(https?://[^/?#]+)([^?#]*)(\?[^#]*)?", 1)
    If @error Then Return ""
    Local $sO = StringLower($m[0]), $sP = "/", $sQ = ""
    If UBound($m) > 1 And $m[1] <> "" Then $sP = $m[1]
    If UBound($m) > 2 Then $sQ = $m[2]

    If StringRegExp($sO, "@|:\d+$") Then Return ""
    If $sQ <> "" And Not $bAllowQuery Then Return ""
    If StringRegExp($sP, "(?i)/(api|admin|cgi-bin|wp-admin|wp-json|wp-login\.php|logout|signout|delete|remove|toggle|unsubscribe|checkout|cart|login|trigger|webhook|service|services)(/|$|\.)") Then Return ""
    If StringRegExp($sQ, "(?i)[?&](action|cmd|do|toggle|delete|logout)=") Then Return ""

    $sP = StringReplace($sP, "/./", "/")
    Local $i, $sTmp
    For $i = 1 To 10
        $sTmp = StringRegExpReplace($sP, "/[^/]+/\.\./", "/", 1)
        If $sTmp = $sP Then ExitLoop
        $sP = $sTmp
    Next
    $sP = StringReplace($sP, "/../", "/")

    Local $sRes = StringReplace($sO & $sP & $sQ, " ", "%20")
    If StringLen($sRes) > 300 Then Return ""
    Return $sRes
EndFunc

Func _Clean($s, $iMax)
    $s = StringRegExpReplace($s, "<[^>]*>", "")
    $s = StringReplace($s, "&amp;", "&")
    $s = StringReplace($s, "&quot;", '"')
    $s = StringReplace($s, "&lt;", "<")
    $s = StringReplace($s, "&gt;", ">")
    $s = StringRegExpReplace($s, "\s+", " ")
    Return StringLeft(StringStripWS($s, 3), $iMax)
EndFunc


; ---------------------------------------------------------------- export for the offline web page

; line: url <TAB> title <TAB> description <TAB> linked hosts  (no IP / reverse DNS)
Func _Export($bManual = False)
    _DbRefresh()
    Local $dOut = ObjCreate("Scripting.Dictionary"), $i, $f, $sLinks
    For $i = 0 To UBound($aLines) - 1
        $f = StringSplit($aLines[$i], @TAB, 2)
        If UBound($f) < 6 Then ContinueLoop
        If Not _IsAllowedHost(_HostOf($f[3])) Then ContinueLoop
        $sLinks = ""
        If UBound($f) > 6 Then $sLinks = $f[6]
        $dOut.Item($f[3]) = $f[3] & @TAB & $f[4] & @TAB & $f[5] & @TAB & $sLinks ; newest entry wins
    Next

    Local $h = FileOpen($EXPORT & ".tmp", 2 + 256) ; UTF-8 without BOM
    If $h = -1 Then
        $sUploadState = "cannot write export"
        If $bManual Then MsgBox(16, "BrAiNSearch", $sUploadState)
        Return
    EndIf
    For $sLine In $dOut.Items
        FileWrite($h, $sLine & @LF)
    Next
    FileClose($h)
    FileMove($EXPORT & ".tmp", $EXPORT, 1)

    Local $bZipped = _Gzip($EXPORT, $EXPORT & ".gz")
    FileDelete($EXPORT) ; only the compressed export is needed
    If $bZipped Then
        $sUploadState = _Upload()
        ; uploaded everywhere: no local copy needed (kept if an upload failed)
        If Not @error And ($sUploadDir <> "" Or $sFtpHost <> "") Then FileDelete($EXPORT & ".gz")
    Else
        $sUploadState = "gzip FAILED"
    EndIf
    $sUploadState &= " " & @HOUR & ":" & @MIN
    If $bManual Then MsgBox(64, "BrAiNSearch", $dOut.Count & " pages exported, " & $sUploadState, 10)
EndFunc

; gzip via the built-in PowerShell, no extra tools needed
Func _Gzip($sSrc, $sDst)
    Local $sCmd = "$ErrorActionPreference='Stop';" & _
            "$i=[IO.File]::OpenRead('" & StringReplace($sSrc, "'", "''") & "');" & _
            "$o=[IO.File]::Create('" & StringReplace($sDst & ".tmp", "'", "''") & "');" & _
            "$z=New-Object IO.Compression.GZipStream($o,[IO.Compression.CompressionMode]::Compress);" & _
            "$i.CopyTo($z);$z.Close();$i.Close()"
    Local $iExit = RunWait('powershell.exe -NoProfile -NonInteractive -Command "' & $sCmd & '"', @ScriptDir, @SW_HIDE)
    If @error Or $iExit <> 0 Then Return False
    Return FileMove($sDst & ".tmp", $sDst, 1) = 1
EndFunc

; uploads under a temp name first, so the web page never gets a half file
Func _Upload()
    Local $sRes = "local only", $sGz = $EXPORT & ".gz", $iFail = 0
    Local $sRemote = StringRegExpReplace($sFtpPath, "(?i)\.gz$", "") & ".gz"

    If $sUploadDir <> "" Then
        Local $sDst = $sUploadDir & "\brain.tsv.gz"
        $sRes = "copy FAILED"
        If FileCopy($sGz, $sDst & ".tmp", 1 + 8) Then
            If FileMove($sDst & ".tmp", $sDst, 1) Then $sRes = "copied"
        EndIf
        If $sRes = "copied" Then
            FileDelete($sUploadDir & "\brain.tsv") ; old uncompressed file
        Else
            $iFail = 1
        EndIf
    EndIf

    If $sFtpHost <> "" Then
        $sRes = "FTP FAILED"
        Local $hOpen = _FTP_Open("BrAiNSearch")
        Local $hConn = _FTP_Connect($hOpen, $sFtpHost, $sFtpUser, $sFtpPass, 1, $iFtpPort)
        If $hConn Then
            If _FTP_FilePut($hConn, $sGz, $sRemote & ".tmp") Then
                _FTP_FileDelete($hConn, $sRemote)
                If _FTP_FileRename($hConn, $sRemote & ".tmp", $sRemote) Then $sRes = "FTP ok"
            EndIf
            If $sRes = "FTP ok" Then _FTP_FileDelete($hConn, StringTrimRight($sRemote, 3)) ; old uncompressed file
            _FTP_Close($hConn)
        EndIf
        If $sRes <> "FTP ok" Then $iFail = 1
        _FTP_Close($hOpen)
    EndIf

    Return SetError($iFail, 0, $sRes)
EndFunc


; ---------------------------------------------------------------- safety (only public web, only 80/443)

; returns the lower-case host if the URL is safe to request, otherwise ""
Func _SafeUrl($sUrl)
    Local $m = StringRegExp($sUrl, "(?i)^(https?)://([^/:@?#]+)(?::(\d+))?(?:[/?#]|$)", 1)
    If @error Then Return ""

    Local $sScheme = StringLower($m[0]), $sHost = StringLower($m[1]), $sPort = ""
    If Not _IsAllowedHost($sHost) Then Return ""
    If UBound($m) > 2 Then $sPort = $m[2]
    If $sPort <> "" Then
        If Not ($sScheme = "http" And $sPort = "80") And Not ($sScheme = "https" And $sPort = "443") Then Return ""
    EndIf

    If Not StringRegExp($sHost, "^\d+\.\d+\.\d+\.\d+$") Then
        If Not StringInStr($sHost, ".") Then Return ""
        If StringRegExp($sHost, "\.(local|lan|home|internal|localdomain|intranet|corp|private|localhost|arpa|box)$") Then Return ""
    EndIf

    If _PublicIp($sHost) = "" Then Return ""
    Return $sHost
EndFunc

Func _PublicIp($sHost)
    If $dIp.Exists($sHost) Then Return $dIp.Item($sHost)

    Local $sIp = $sHost
    If Not StringRegExp($sHost, "^\d+\.\d+\.\d+\.\d+$") Then
        $sIp = TCPNameToIP($sHost)
        If @error Then $sIp = ""
    EndIf
    If Not _IsPublic($sIp) Then $sIp = ""

    If $dIp.Count > 20000 Then $dIp.RemoveAll()
    $dIp.Item($sHost) = $sIp
    Return $sIp
EndFunc

Func _IsPublic($sIp)
    Local $a = StringSplit($sIp, ".", 2)
    If UBound($a) <> 4 Then Return False
    Local $o1 = Int($a[0]), $o2 = Int($a[1]), $o3 = Int($a[2])

    If $o1 = 0 Or $o1 = 10 Or $o1 = 127 Or $o1 >= 224 Then Return False
    If $o1 = 169 And $o2 = 254 Then Return False
    If $o1 = 172 And $o2 >= 16 And $o2 <= 31 Then Return False
    If $o1 = 192 And $o2 = 168 Then Return False
    If $o1 = 100 And $o2 >= 64 And $o2 <= 127 Then Return False
    If $o1 = 192 And $o2 = 0 And ($o3 = 0 Or $o3 = 2) Then Return False
    If $o1 = 198 And ($o2 = 18 Or $o2 = 19) Then Return False
    If $o1 = 198 And $o2 = 51 And $o3 = 100 Then Return False
    If $o1 = 203 And $o2 = 0 And $o3 = 113 Then Return False
    Return True
EndFunc

Func _HostInfo($sUrl)
    Local $sHost = _HostOf($sUrl)
    If $sHost = "" Then Return "|"
    If $dHost.Exists($sHost) Then Return $dHost.Item($sHost)

    Local $sIp = _PublicIp($sHost), $sRev = ""
    If $sIp <> "" Then $sRev = _RevDns($sIp)

    If $dHost.Count > 5000 Then $dHost.RemoveAll()
    $dHost.Item($sHost) = $sIp & "|" & $sRev
    Return $sIp & "|" & $sRev
EndFunc

Func _RevDns($sIp)
    Local $r = DllCall("ws2_32.dll", "ulong", "inet_addr", "str", $sIp)
    If @error Then Return ""
    Local $tAddr = DllStructCreate("ulong")
    DllStructSetData($tAddr, 1, $r[0])
    Local $p = DllCall("ws2_32.dll", "ptr", "gethostbyaddr", "struct*", $tAddr, "int", 4, "int", 2)
    If @error Or $p[0] = 0 Then Return ""
    Local $tHost = DllStructCreate("ptr", $p[0])
    Local $pName = DllStructGetData($tHost, 1)
    If $pName = 0 Then Return ""
    Return DllStructGetData(DllStructCreate("char[255]", $pName), 1)
EndFunc


; ---------------------------------------------------------------- robots.txt

; rules are cached per origin as lines "A|pattern", "D|pattern", "C|crawl-delay"; empty string = everything allowed
Func _RobotsRules($sHost)
    If $dRobots.Exists("https://" & $sHost) Then Return $dRobots.Item("https://" & $sHost)
    If $dRobots.Exists("http://" & $sHost) Then Return $dRobots.Item("http://" & $sHost)
    Return ""
EndFunc

Func _RobotsOk($sUrl)
    Local $m = StringRegExp($sUrl, "^(https?://[^/?#]+)(.*)$", 1)
    If @error Then Return False
    Local $sOrigin = StringLower($m[0]), $sPath = $m[1]
    If $sPath = "" Then $sPath = "/"

    If Not $dRobots.Exists($sOrigin) Then
        If $dRobots.Count > 5000 Then $dRobots.RemoveAll()
        $dRobots.Item($sOrigin) = _RobotsGet($sOrigin)
    EndIf

    Local $sRules = $dRobots.Item($sOrigin)
    If $sRules = "" Then Return True

    Local $aR = StringSplit(StringTrimRight($sRules, 1), @LF, 2)
    Local $i, $sType, $sPat, $bEnd, $sRe, $iBest = -1, $bAllow = True

    For $i = 0 To UBound($aR) - 1
        $sType = StringLeft($aR[$i], 1)
        If $sType = "C" Then ContinueLoop
        $sPat = StringTrimLeft($aR[$i], 2)
        $bEnd = (StringRight($sPat, 1) = "$")
        If $bEnd Then $sPat = StringTrimRight($sPat, 1)

        $sRe = StringRegExpReplace($sPat, "([\\.+?()\[\]{}^|$])", "\\\1")
        $sRe = "^" & StringReplace($sRe, "*", ".*")
        If $bEnd Then $sRe &= "$"

        If StringRegExp($sPath, $sRe) Then
            If StringLen($sPat) > $iBest Or (StringLen($sPat) = $iBest And $sType = "A") Then
                $iBest = StringLen($sPat)
                $bAllow = ($sType = "A")
            EndIf
        EndIf
    Next

    Return $bAllow
EndFunc

Func _RobotsGet($sOrigin)
    Local $sCur = $sOrigin & "/robots.txt", $iHop, $iStatus, $b

    For $iHop = 0 To 3
        If _SafeUrl($sCur) = "" Then Return "D|/" & @LF
        _WaitHost(_HostOf($sCur))
        $iStatus = _Req($sCur)

        If $iStatus = 301 Or $iStatus = 302 Or $iStatus = 307 Or $iStatus = 308 Then
            If $sLoc = "" Then Return "D|/" & @LF
            $sCur = _Abs($sCur, $sLoc)
            If $sCur = "" Then Return "D|/" & @LF
            ContinueLoop
        EndIf

        If $iStatus = 200 Then
            $b = $oHttp.ResponseBody
            If @error Then Return ""
            If BinaryLen($b) > 500000 Then $b = BinaryMid($b, 1, 500000)
            Return _RobotsParse(BinaryToString($b, 4))
        EndIf

        If $iStatus >= 400 And $iStatus < 500 Then Return ""
        Return "D|/" & @LF
    Next
    Return "D|/" & @LF
EndFunc

Func _RobotsParse($sTxt)
    Local $aL = StringSplit(StringStripCR($sTxt), @LF, 2)
    Local $sOwn = "", $sStar = "", $bSawOwn = False
    Local $bInAgents = False, $bOwn = False, $bStar = False
    Local $i, $sLine, $m, $sKey, $sVal, $sRule

    For $i = 0 To UBound($aL) - 1
        $sLine = StringStripWS(StringRegExpReplace($aL[$i], "#.*$", ""), 3)
        If $sLine = "" Then ContinueLoop
        $m = StringRegExp($sLine, "(?i)^([a-z\-]+)\s*:\s*(.*)$", 1)
        If @error Then ContinueLoop
        $sKey = StringLower($m[0])
        $sVal = $m[1]

        If $sKey = "user-agent" Then
            If Not $bInAgents Then
                $bOwn = False
                $bStar = False
                $bInAgents = True
            EndIf
            If $sVal = "*" Then $bStar = True
            If StringInStr(StringLower($sVal), "brainsearch") Then
                $bOwn = True
                $bSawOwn = True
            EndIf
        Else
            $bInAgents = False
            $sRule = ""
            If ($sKey = "disallow" Or $sKey = "allow") And $sVal <> "" Then
                $sRule = StringUpper(StringLeft($sKey, 1)) & "|" & $sVal & @LF
            ElseIf $sKey = "crawl-delay" And Int($sVal) > 0 Then
                $sRule = "C|" & Int($sVal) & @LF
            EndIf
            If $sRule <> "" Then
                If $bOwn Then $sOwn &= $sRule
                If $bStar Then $sStar &= $sRule
            EndIf
        EndIf
    Next

    If $bSawOwn Then Return $sOwn
    Return $sStar
EndFunc


; ---------------------------------------------------------------- server + tray admin

Func _ServerMain()
    TCPStartup()
    OnAutoItExitRegister("_Cleanup")
    FileDelete($PAUSEFLAG)
    FileDelete($STATUS)

    Opt("TrayMenuMode", 3)
    $idOpen = TrayCreateItem("Open web UI")
    $idExport = TrayCreateItem("Export brain.tsv")
    $idOptions = TrayCreateItem("Options...")
    TrayCreateItem("")
    $idPause = TrayCreateItem("Pause crawler")
    $idStop = TrayCreateItem("Stop crawler")
    TrayCreateItem("")
    $idAuto = TrayCreateItem("Start with Windows")
    If RegRead($RUNKEY, "BrAiNSearch") = _AutoStartCmd() Then TrayItemSetState($idAuto, $TRAY_CHECKED)
    $idExit = TrayCreateItem("Exit")
    TraySetState($TRAY_ICONSTATE_SHOW)

    _Migrate()
    _CompressData()
    _StartCrawler()

    _StartWeb()

    Local $iSock, $sHost, $tTip = TimerInit(), $tExport = TimerInit()
    _UpdateTip()

    While 1
        If $iListen >= 0 Then
            $iSock = TCPAccept($iListen)
            If $iSock >= 0 Then _Serve($iSock)
        EndIf

        Switch TrayGetMsg()
            Case $idOpen
                $sHost = $sBind
                If $sHost = "0.0.0.0" Then $sHost = "127.0.0.1"
                ShellExecute("http://" & $sHost & ":" & $iPort & "/")
            Case $idOptions
                _Options()
                _UpdateTip()
            Case $idExport
                _Export(True)
                _UpdateTip()
            Case $idPause
                _TogglePause()
                _UpdateTip()
            Case $idStop
                _ToggleStop()
                _UpdateTip()
            Case $idAuto
                _ToggleAutoStart()
            Case $idExit
                ExitLoop
        EndSwitch

        If TimerDiff($tTip) > 5000 Then
            _UpdateTip()
            $tTip = TimerInit()
        EndIf

        If $iExportMin > 0 And TimerDiff($tExport) >= $iExportMin * 60000 Then
            _Export()
            $tExport = TimerInit()
        EndIf

        Sleep(10)
    WEnd
EndFunc

; (re)starts or stops the local web server according to the config
Func _StartWeb()
    If $iListen >= 0 Then TCPCloseSocket($iListen)
    $iListen = -1
    TrayItemSetState($idOpen, $TRAY_DISABLE)
    If Not $bWeb Then Return

    $iListen = TCPListen($sBind, $iPort)
    If @error Then
        $iListen = -1
        MsgBox(16, "BrAiNSearch", "Cannot listen on " & $sBind & ":" & $iPort)
        Return
    EndIf
    TrayItemSetState($idOpen, $TRAY_ENABLE)
EndFunc


; ---------------------------------------------------------------- options window

Func _Options()
    TrayItemSetState($idOptions, $TRAY_DISABLE)
    Local $hGui = GUICreate("BrAiNSearch Options", 420, 478)

    GUICtrlCreateGroup("Web server", 10, 8, 400, 52)
    Local $cWeb = _Check("Enabled", 22, 28, "WebServer")
    GUICtrlSetPos($cWeb, 22, 28, 70, 20)
    GUICtrlCreateLabel("Bind IP", 120, 31, 40, 18)
    Local $cBind = GUICtrlCreateInput($sBind, 164, 28, 95, 21)
    GUICtrlCreateLabel("Port", 270, 31, 30, 18)
    Local $cPort = GUICtrlCreateInput($iPort, 305, 28, 90, 21, $ES_NUMBER)

    GUICtrlCreateGroup("Export", 10, 68, 400, 108)
    GUICtrlCreateLabel("Every (minutes, 0 = off)", 22, 91, 130, 18)
    Local $cEvery = GUICtrlCreateInput($iExportMin, 160, 88, 70, 21, $ES_NUMBER)
    Local $cDirOn = _Check("Copy to folder / SMB share", 22, 115, "UploadDirOn")
    Local $cDir = GUICtrlCreateInput(IniRead($INI, "cfg", "UploadDir", ""), 22, 142, 300, 21)
    Local $cBrowse = GUICtrlCreateButton("Browse...", 328, 140, 70, 25)

    GUICtrlCreateGroup("FTP upload", 10, 184, 400, 160)
    Local $cFtpOn = _Check("Enabled", 22, 204, "FtpOn")
    Local $cHost = _Field("Host", 232, "FtpHost", "")
    Local $cFtpPort = _Field("Port", 258, "FtpPort", "21")
    Local $cUser = _Field("User", 284, "FtpUser", "")
    Local $cPass = _Field("Password", 310, "FtpPass", "", $ES_PASSWORD)

    GUICtrlCreateGroup("Crawler", 10, 350, 400, 80)
    GUICtrlCreateLabel("Delay per host (ms)", 22, 374, 100, 18)
    Local $cDelay = GUICtrlCreateInput($iDelay, 126, 371, 70, 21, $ES_NUMBER)
    GUICtrlCreateLabel("Timeout (ms)", 222, 374, 75, 18)
    Local $cTimeout = GUICtrlCreateInput($iTimeout, 305, 371, 90, 21, $ES_NUMBER)

    GUICtrlCreateLabel("Max pages/host", 22, 402, 100, 18)
    Local $cMax = GUICtrlCreateInput($iMaxHost, 126, 399, 70, 21, $ES_NUMBER)
    Local $cQuery = _Check("Allow query strings (?...)", 222, 399, "AllowQuery")
    GUICtrlSetPos($cQuery, 222, 399, 180, 20)

    Local $cSave = GUICtrlCreateButton("Save", 244, 442, 80, 27)
    Local $cCancel = GUICtrlCreateButton("Cancel", 330, 442, 80, 27)
    GUISetState(@SW_SHOW, $hGui)

    Local $sDir, $iOldDelay = $iDelay, $iOldTimeout = $iTimeout
    Local $iOldMax = $iMaxHost, $bOldQuery = $bAllowQuery
    While 1
        Switch GUIGetMsg()
            Case $GUI_EVENT_CLOSE, $cCancel
                ExitLoop
            Case $cBrowse
                $sDir = FileSelectFolder("Upload folder", "", 0, "", $hGui)
                If Not @error Then GUICtrlSetData($cDir, $sDir)
            Case $cSave
                _Save("WebServer", $cWeb, True)
                _Save("Bind", $cBind)
                _Save("Port", $cPort)
                _Save("MaxPagesPerHost", $cMax)
                _Save("AllowQuery", $cQuery, True)
                _Save("ExportEveryMin", $cEvery)
                _Save("UploadDirOn", $cDirOn, True)
                _Save("UploadDir", $cDir)
                _Save("FtpOn", $cFtpOn, True)
                _Save("FtpHost", $cHost)
                _Save("FtpPort", $cFtpPort)
                _Save("FtpUser", $cUser)
                _Save("FtpPass", $cPass)
                _Save("HostDelayMs", $cDelay)
                _Save("TimeoutMs", $cTimeout)
                _LoadConfig()
                _StartWeb()
                ; the crawler reads the ini only on start
                If Not $bStopped And ($iDelay <> $iOldDelay Or $iTimeout <> $iOldTimeout Or $iMaxHost <> $iOldMax Or $bAllowQuery <> $bOldQuery) Then
                    _StopCrawler()
                    _StartCrawler()
                EndIf
                ExitLoop
        EndSwitch
    WEnd

    GUIDelete($hGui)
    TrayItemSetState($idOptions, $TRAY_ENABLE)
EndFunc

Func _Check($sText, $x, $y, $sKey)
    Local $id = GUICtrlCreateCheckbox($sText, $x, $y, 200, 20)
    If IniRead($INI, "cfg", $sKey, "0") = "1" Then GUICtrlSetState($id, $GUI_CHECKED)
    Return $id
EndFunc

Func _Field($sLabel, $y, $sKey, $sDefault, $iStyle = 0)
    GUICtrlCreateLabel($sLabel, 22, $y + 3, 80, 18)
    Local $sVal = IniRead($INI, "cfg", $sKey, $sDefault)
    If $iStyle Then Return GUICtrlCreateInput($sVal, 110, $y, 288, 21, BitOR($iStyle, $ES_AUTOHSCROLL))
    Return GUICtrlCreateInput($sVal, 110, $y, 288, 21)
EndFunc

Func _Save($sKey, $id, $bCheck = False)
    Local $sVal = StringStripWS(GUICtrlRead($id), 3)
    If $bCheck Then $sVal = String(Int(BitAND(GUICtrlRead($id), $GUI_CHECKED) = $GUI_CHECKED))
    IniWrite($INI, "cfg", $sKey, $sVal)
EndFunc


; one time: shrink an old database to one start page per main domain (backup: .bak)
Func _Migrate()
    If IniRead($INI, "cfg", "DbVersion", "1") = "2" Then Return
    Local $h = FileOpen($DB, 256)
    If $h <> -1 Then
        Local $a = StringSplit(FileRead($h), @LF, 2), $f, $m, $sDom, $sOut, $sNew, $sList, $i
        FileClose($h)
        If Not FileExists($DB & ".bak") And Not FileCopy($DB, $DB & ".bak") Then Return

        Local $dKeep = ObjCreate("Scripting.Dictionary"), $dOut
        For $i = 0 To UBound($a) - 1
            $f = StringSplit($a[$i], @TAB, 2)
            If UBound($f) < 6 Then ContinueLoop
            $m = StringRegExp($f[3], "^(https?)://(www\.)?([^/]+)/$", 1)
            If @error Then ContinueLoop
            $sDom = _MainDomain($m[2])
            If $m[2] <> $sDom Or _IsJunk($f[4]) Then ContinueLoop
            If $dKeep.Exists($sDom) And $m[1] <> "" Then ContinueLoop

            $sList = ""
            If UBound($f) > 6 Then
                $dOut = ObjCreate("Scripting.Dictionary")
                For $sOut In StringSplit($f[6], ",", 2)
                    $sOut = _MainDomain($sOut)
                    If $sOut <> "" And $sOut <> $sDom Then $dOut.Item($sOut) = 1
                Next
                For $sOut In $dOut.Keys
                    $sList &= "," & $sOut
                Next
            EndIf
            $dKeep.Item($sDom) = $f[0] & @TAB & $f[1] & @TAB & $f[2] & @TAB & $m[0] & "://" & $sDom & "/" & @TAB & $f[4] & @TAB & $f[5] & @TAB & StringTrimLeft($sList, 1)
        Next

        $h = FileOpen($DB, 2 + 256)
        If $h = -1 Then Return
        For $sNew In $dKeep.Items
            FileWrite($h, $sNew & @LF)
        Next
        FileClose($h)
    EndIf
    IniWrite($INI, "cfg", "DbVersion", "2")
EndFunc

; transparent NTFS compression: crawler and search keep using the files as usual
Func _CompressData()
    If Not FileExists($DB) Then FileClose(FileOpen($DB, 1))
    RunWait('compact.exe /c /q "' & $bsfiles_path & '"', @ScriptDir, @SW_HIDE) ; new files inherit
    RunWait('compact.exe /c /q "' & $DB & '"', @ScriptDir, @SW_HIDE) ; existing DB
EndFunc

Func _StartCrawler()
    Local $sArgs = " /crawler " & @AutoItPID
    If @Compiled Then
        $iPid = Run('"' & @ScriptFullPath & '"' & $sArgs, @ScriptDir, @SW_HIDE)
    Else
        $iPid = Run('"' & @AutoItExe & '" "' & @ScriptFullPath & '"' & $sArgs, @ScriptDir, @SW_HIDE)
    EndIf
EndFunc

Func _StopCrawler()
    If $iPid Then ProcessClose($iPid)
    $iPid = 0
EndFunc

Func _TogglePause()
    If $bPaused Then
        FileDelete($PAUSEFLAG)
        $bPaused = False
        TrayItemSetText($idPause, "Pause crawler")
    Else
        FileWrite($PAUSEFLAG, "1")
        $bPaused = True
        TrayItemSetText($idPause, "Resume crawler")
    EndIf
EndFunc

Func _ToggleStop()
    If $bStopped Then
        _StartCrawler()
        $bStopped = False
        TrayItemSetText($idStop, "Stop crawler")
        TrayItemSetState($idPause, $TRAY_ENABLE)
    Else
        _StopCrawler()
        $bStopped = True
        TrayItemSetText($idStop, "Start crawler")
        TrayItemSetState($idPause, $TRAY_DISABLE)
        FileDelete($PAUSEFLAG)
        $bPaused = False
        TrayItemSetText($idPause, "Pause crawler")
    EndIf
EndFunc

; autostart for the current user only, no admin rights needed
Func _AutoStartCmd()
    If @Compiled Then Return '"' & @ScriptFullPath & '"'
    Return '"' & @AutoItExe & '" "' & @ScriptFullPath & '"'
EndFunc

Func _ToggleAutoStart()
    If RegRead($RUNKEY, "BrAiNSearch") = _AutoStartCmd() Then
        If RegDelete($RUNKEY, "BrAiNSearch") = 1 Then TrayItemSetState($idAuto, $TRAY_UNCHECKED)
    Else
        If RegWrite($RUNKEY, "BrAiNSearch", "REG_SZ", _AutoStartCmd()) Then TrayItemSetState($idAuto, $TRAY_CHECKED)
    EndIf
EndFunc

Func _State()
    If $bStopped Then Return "stopped"
    If $bPaused Then Return "paused"
    Return "running"
EndFunc

Func _UpdateTip()
    TraySetToolTip("BrAiNSearch" & @CRLF & _PageCount() & " pages | " & _State() & @CRLF & $sUploadState)
EndFunc

Func _Cleanup()
    _StopCrawler()
    FileDelete($PAUSEFLAG)
    TCPShutdown()
EndFunc

Func _Serve($iSock)
    Local $sReq = "", $sData, $t = TimerInit()
    Do
        $sData = TCPRecv($iSock, 4096)
        If @error Then ExitLoop
        If $sData = "" Then Sleep(5)
        $sReq &= $sData
    Until StringInStr($sReq, @CRLF & @CRLF) Or TimerDiff($t) > 1500

    Local $m = StringRegExp($sReq, "^GET (\S+)", 1)
    If @error Then
        TCPCloseSocket($iSock)
        Return
    EndIf

    Local $sPath = $m[0]
    If StringLeft($sPath, 7) = "/search" Then
        _Send($iSock, "200 OK", "application/json; charset=utf-8", _Search($sPath))
    ElseIf $sPath = "/stats" Then
        _Send($iSock, "200 OK", "application/json; charset=utf-8", _Stats())
    ElseIf $sPath = "/" Then
        _Send($iSock, "200 OK", "text/html; charset=utf-8", _Html())
    Else
        _Send($iSock, "404 Not Found", "text/plain", "not found")
    EndIf
    TCPCloseSocket($iSock)
EndFunc

Func _Send($iSock, $sStatus, $sType, $sBody)
    Local $b = StringToBinary($sBody, 4)
    Local $sHead = "HTTP/1.1 " & $sStatus & @CRLF & "Content-Type: " & $sType & @CRLF & "Content-Length: " & BinaryLen($b) & @CRLF & "Cache-Control: no-store" & @CRLF & "Connection: close" & @CRLF & @CRLF
    Local $t = TimerInit(), $iSent

    TCPSend($iSock, $sHead)
    While BinaryLen($b) > 0 And TimerDiff($t) < 5000
        $iSent = TCPSend($iSock, $b)
        If @error Then ExitLoop
        If $iSent = 0 Then
            Sleep(5)
        Else
            $b = BinaryMid($b, $iSent + 1)
        EndIf
    WEnd
EndFunc

Func _DbRefresh()
    Local $iSize = FileGetSize($DB)
    If $iSize = $iCacheSize Then Return
    $iCacheSize = $iSize

    Local $sAll = ""
    Local $h = FileOpen($DB, 256)
    If $h <> -1 Then
        $sAll = FileRead($h)
        FileClose($h)
    EndIf
    $aLines = StringSplit($sAll, @LF, 2)
EndFunc

Func _PageCount()
    _DbRefresh()
    Local $n = UBound($aLines)
    If $aLines[$n - 1] = "" Then $n -= 1
    Return $n
EndFunc

Func _Search($sPath)
    Local $m = StringRegExp($sPath, "[?&]q=([^&]*)", 1)
    If @error Then Return '{"r":[]}'

    Local $sQ = StringLower(StringStripWS(_UrlDecode($m[0]), 7))
    If $sQ = "" Then Return '{"r":[]}'

    Local $aW = StringSplit($sQ, " ", 2)
    _DbRefresh()

    Local $sT = "", $sO = "", $iHits = 0
    Local $i, $j, $aF, $sHay, $sTitle, $bAll, $bTitle, $sItem

    For $i = UBound($aLines) - 1 To 0 Step -1
        $aF = StringSplit($aLines[$i], @TAB, 2)
        If UBound($aF) < 6 Then ContinueLoop

        $sHay = StringLower($aF[1] & " " & $aF[2] & " " & $aF[3] & " " & $aF[4] & " " & $aF[5])
        $sTitle = StringLower($aF[4])
        $bAll = True
        $bTitle = True

        For $j = 0 To UBound($aW) - 1
            If Not StringInStr($sHay, $aW[$j]) Then
                $bAll = False
                ExitLoop
            EndIf
            If Not StringInStr($sTitle, $aW[$j]) Then $bTitle = False
        Next
        If Not $bAll Then ContinueLoop

        $sItem = '{"u":"' & _J($aF[3]) & '","t":"' & _J($aF[4]) & '","d":"' & _J($aF[5]) & '","ip":"' & _J($aF[1]) & '","h":"' & _J($aF[2]) & '"}'
        If $bTitle Then
            If $sT <> "" Then $sT &= ","
            $sT &= $sItem
        Else
            If $sO <> "" Then $sO &= ","
            $sO &= $sItem
        EndIf

        $iHits += 1
        If $iHits >= 100 Then ExitLoop
    Next

    If $sT <> "" And $sO <> "" Then $sT &= ","
    Return '{"r":[' & $sT & $sO & ']}'
EndFunc

Func _Stats()
    Local $a = StringSplit(FileRead($STATUS), "|", 2), $iHosts = 0
    If UBound($a) >= 1 Then $iHosts = Int($a[0])
    Return '{"pages":' & _PageCount() & ',"hosts":' & $iHosts & ',"state":"' & _State() & '"}'
EndFunc

Func _J($s)
    $s = StringReplace($s, "\", "\\")
    $s = StringReplace($s, '"', '\"')
    Return StringRegExpReplace($s, "[\x00-\x1F]", " ")
EndFunc

Func _UrlDecode($s)
    $s = StringReplace($s, "+", " ")
    Local $sHex = "0x", $c, $i, $iLen = StringLen($s)
    For $i = 1 To $iLen
        $c = StringMid($s, $i, 1)
        If $c = "%" And $i + 2 <= $iLen Then
            $sHex &= StringMid($s, $i + 1, 2)
            $i += 2
        Else
            $sHex &= StringTrimLeft(StringToBinary($c, 4), 2)
        EndIf
    Next
    Return BinaryToString(Binary($sHex), 4)
EndFunc

Func _Html()
    Local $s = ""
    $s &= '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>BrAiNSearch</title>' & @LF
    $s &= '<style>' & @LF
    $s &= 'body{background:#0b0f14;color:#cfe8ff;font:15px Consolas,monospace;max-width:820px;margin:30px auto;padding:0 14px}' & @LF
    $s &= 'h2{color:#3da9fc;letter-spacing:2px}' & @LF
    $s &= 'input{width:100%;box-sizing:border-box;background:#111823;color:#cfe8ff;border:1px solid #2a3a50;padding:10px;font:inherit;outline:none}' & @LF
    $s &= 'input:focus{border-color:#3da9fc}' & @LF
    $s &= '.r{margin:16px 0;word-break:break-all}.r a{color:#3da9fc;text-decoration:none;font-size:16px}' & @LF
    $s &= '.m{color:#6b86a3;font-size:12px}.d{color:#9ab}#s{color:#6b86a3;font-size:12px;margin:8px 0}' & @LF
    $s &= '</style>' & @LF
    $s &= '<h2>BrAiNSearch</h2><input id="q" placeholder="search..." autofocus><div id="s"></div><div id="o"></div>' & @LF
    $s &= '<script>' & @LF
    $s &= 'var q=document.getElementById("q"),o=document.getElementById("o"),s=document.getElementById("s"),t;' & @LF
    $s &= 'function el(tag,cls,txt){var e=document.createElement(tag);if(cls)e.className=cls;if(txt)e.textContent=txt;return e}' & @LF
    $s &= 'function go(){var v=q.value.trim();o.textContent="";if(!v)return;' & @LF
    $s &= 'fetch("/search?q="+encodeURIComponent(v)).then(function(r){return r.json()}).then(function(d){o.textContent="";' & @LF
    $s &= 'd.r.forEach(function(x){var b=el("div","r"),a=el("a","",x.t||x.u);' & @LF
    $s &= 'if(/^https?:\/\//i.test(x.u))a.href=x.u;a.target="_blank";a.rel="noopener noreferrer";b.appendChild(a);' & @LF
    $s &= 'b.appendChild(el("div","m",x.u+"  |  "+x.ip+(x.h?"  |  "+x.h:"")));' & @LF
    $s &= 'if(x.d)b.appendChild(el("div","d",x.d));o.appendChild(b)});' & @LF
    $s &= 'if(!d.r.length)o.textContent="no results"})}' & @LF
    $s &= 'q.addEventListener("input",function(){clearTimeout(t);t=setTimeout(go,250)});' & @LF
    $s &= 'function st(){fetch("/stats").then(function(r){return r.json()}).then(function(d){s.textContent=d.pages+" pages | "+d.hosts+" hosts queued | crawler "+d.state})}' & @LF
    $s &= 'st();setInterval(st,5000);' & @LF
    $s &= '</script>' & @LF
    Return $s
EndFunc
