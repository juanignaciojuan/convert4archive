@echo off
setlocal enabledelayedexpansion

rem ===================== USER OPTIONS =====================
rem Set PREVIEW=1 to print commands without encoding.
if not defined PREVIEW set "PREVIEW=0"
for /f %%P in ("%PREVIEW%") do set "PREVIEW=%%~P"

rem Prefer Intel Quick Sync for speed (1=on, 0=off). For best archival quality keep 0.
if not defined PREFER_QSV set "PREFER_QSV=1"

rem Optional: process only one grouped clip key (example: set TEST_CLIP=11)
if not defined TEST_CLIP set "TEST_CLIP="

rem Total source size threshold (bytes) to switch to faster profile for long/heavy clips.
if not defined LONG_BYTES set "LONG_BYTES=8000000000"

rem ===================== PATHS =====================
set "OUTDIR=%~dp0mp4"
if not exist "%OUTDIR%" mkdir "%OUTDIR%"
set "TMPDIR=%~dp0_tmp_concat"
if exist "%TMPDIR%" rd /s /q "%TMPDIR%"
mkdir "%TMPDIR%" >nul 2>&1
set "JOBS=%TMPDIR%\jobs.tsv"
set "INDEX=%TMPDIR%\index.tsv"
set "SORTED=%TMPDIR%\index_sorted.tsv"

where ffmpeg >nul 2>&1
if errorlevel 1 (
  echo ERROR: ffmpeg was not found in PATH.
  goto :cleanup
)

where ffprobe >nul 2>&1
if errorlevel 1 (
  echo ERROR: ffprobe was not found in PATH.
  goto :cleanup
)

rem Detect hardware encoder (Intel Quick Sync)
set "VENCODER="
ffmpeg -hide_banner -encoders 2>nul | findstr /I "h264_qsv" >nul
if %errorlevel%==0 (
  set "VENCODER=h264_qsv"
  echo Found h264_qsv encoder.
) else (
  echo h264_qsv not found.
)

rem Build index of all supported files in script folder.
for %%E in (avi mkv vob vro mpg mpeg mov ts m2ts flv wmv mp4) do (
  for %%F in ("%~dp0*.%%E") do (
    if exist "%%F" (
      set "BASE=%%~nF"
      set "KEY=!BASE!"
      set "PART=0"

      echo(!BASE!| findstr /R /I "^[0-9][0-9]*_[0-9][0-9]*$" >nul
      if !errorlevel! EQU 0 (
        for /f "tokens=1,2 delims=_" %%K in ("!BASE!") do (
          set "KEY=%%K"
          set "PART=%%L"
        )
      )

      set "PARTPAD=00000!PART!"
      set "PARTPAD=!PARTPAD:~-5!"
      >>"%INDEX%" echo !KEY!^|!PARTPAD!^|%%~fF
    )
  )
)

if not exist "%INDEX%" (
  echo No matching video files found next to %~nx0.
  goto :cleanup
)

sort "%INDEX%" /o "%SORTED%"

set "CURKEY="
set "LISTFILE="
set /a PARTCOUNT=0
for /f "usebackq tokens=1,2* delims=|" %%A in ("%SORTED%") do (
  if /I not "!CURKEY!"=="%%A" (
    if defined CURKEY (
      >>"%JOBS%" echo !CURKEY!^|!LISTFILE!^|!PARTCOUNT!
    )
    set "CURKEY=%%A"
    set "LISTFILE=%TMPDIR%\%%A.txt"
    >"!LISTFILE!" rem.
    set /a PARTCOUNT=0
  )

  >>"!LISTFILE!" echo file '%%C'
  set /a PARTCOUNT+=1
)

if defined CURKEY (
  >>"%JOBS%" echo !CURKEY!^|!LISTFILE!^|!PARTCOUNT!
)

if not exist "%JOBS%" (
  echo ERROR: failed to build grouped input lists.
  goto :cleanup
)

set "FOUND="
for /f "usebackq tokens=1-3 delims=|" %%A in ("%JOBS%") do (
  if not defined TEST_CLIP (
    set "FOUND=1"
    call :PROCESS_ONE "%%~A" "%%~B" "%%~C"
  ) else (
    if /I "%%~A"=="%TEST_CLIP%" (
      set "FOUND=1"
      call :PROCESS_ONE "%%~A" "%%~B" "%%~C"
    )
  )
)

if not defined FOUND (
  if defined TEST_CLIP (
    echo No matching clip key "%TEST_CLIP%" found.
  ) else (
    echo No matching video files found next to %~nx0.
  )
) else (
  echo Done. Files saved to "%OUTDIR%".
)

:cleanup
if exist "%TMPDIR%" rd /s /q "%TMPDIR%"

goto :eof

:PROCESS_ONE
setlocal enabledelayedexpansion
set "NAME=%~1"
set "LIST=%~2"
set "PARTS=%~3"
set "TOTALBYTES=0"
set "OUT=%OUTDIR%\!NAME!.mp4"
set "TMP_OUT=!OUT!.tmp.mp4"
set "PASSLOG=%TMPDIR%\pass_!NAME!"

set "PS_LIST=!LIST!"
for /f %%S in ('powershell -NoProfile -Command "$sum=0; foreach($line in Get-Content -LiteralPath $env:PS_LIST){ if($line.Length -gt 7 -and $line.Substring(0,6) -eq \"file '\"){ $p=$line.Substring(6,$line.Length-7); if(Test-Path -LiteralPath $p){ $sum += (Get-Item -LiteralPath $p).Length } } }; [int64]$sum"') do set "TOTALBYTES=%%S"
if not defined TOTALBYTES set "TOTALBYTES=0"

set "ISLONG=0"
if !TOTALBYTES! GEQ %LONG_BYTES% set "ISLONG=1"

set "VFILTER=bwdif=mode=send_frame:parity=auto:deint=all"
if "!ISLONG!"=="1" set "VFILTER=yadif=mode=send_frame:parity=auto:deint=all"
set "PROFILEMSG=Profile: SHORT (archival high quality)."
if "!ISLONG!"=="1" set "PROFILEMSG=Profile: LONG (archival high quality, faster preset)."

set "ENCMSG=Encoder: libx264 (CPU)."
set "VARGS=-c:v libx264 -pix_fmt yuv420p"
if "!ISLONG!"=="1" (
  set "VARGS=!VARGS! -preset medium -crf 15"
) else (
  set "VARGS=!VARGS! -preset slow -crf 14"
)

if "%PREFER_QSV%"=="1" if defined VENCODER (
  set "ENCMSG=Encoder: h264_qsv (Intel Quick Sync preferred)."
  if "!ISLONG!"=="1" (
    set "VARGS=-c:v %VENCODER% -global_quality 14"
  ) else (
    set "VARGS=-c:v %VENCODER% -global_quality 12"
  )
)

echo.
echo ============================================================
echo Clip !NAME!   parts=!PARTS!   bytes=!TOTALBYTES!
echo !PROFILEMSG!
echo !ENCMSG!
echo Output : "!OUT!"

if "%PREVIEW%"=="1" (
  echo PREVIEW: ffmpeg will read concat list "!LIST!"
  endlocal & exit /b 0
)

ffmpeg -y -hide_banner -loglevel error -stats ^
  -f concat -safe 0 -fflags +genpts -err_detect ignore_err -avoid_negative_ts make_zero -i "!LIST!" ^
  -map 0:v:0 -map 0:a? -map 0:s? ^
  -vf "!VFILTER!" ^
  !VARGS! ^
  -c:a aac -b:a 192k -ac 2 ^
  -c:s mov_text ^
  "!OUT!"

if errorlevel 1 (
  echo Primary encode failed. Retrying with libx264 CPU fallback...
  if "!ISLONG!"=="1" (
    ffmpeg -y -hide_banner -loglevel error -stats ^
      -f concat -safe 0 -fflags +genpts -err_detect ignore_err -avoid_negative_ts make_zero -i "!LIST!" ^
      -map 0:v:0 -map 0:a? -map 0:s? ^
      -vf "!VFILTER!" ^
      -c:v libx264 -preset medium -crf 15 -pix_fmt yuv420p -threads 0 ^
      -c:a aac -b:a 192k -ac 2 ^
      -c:s mov_text ^
      "!OUT!"
  ) else (
    ffmpeg -y -hide_banner -loglevel error -stats ^
      -f concat -safe 0 -fflags +genpts -err_detect ignore_err -avoid_negative_ts make_zero -i "!LIST!" ^
      -map 0:v:0 -map 0:a? -map 0:s? ^
      -vf "!VFILTER!" ^
      -c:v libx264 -preset slow -crf 14 -pix_fmt yuv420p -threads 0 ^
      -c:a aac -b:a 192k -ac 2 ^
      -c:s mov_text ^
      "!OUT!"
  )
)

for %%O in ("!OUT!") do set "OUTBYTES=%%~zO"
set "OVERSIZE=0"
for /f %%R in ('powershell -NoProfile -Command "$o=[int64](!OUTBYTES!);$i=[int64](!TOTALBYTES!); if($o -gt $i){'1'}else{'0'}"') do set "OVERSIZE=%%R"

if "!OVERSIZE!"=="1" (
  echo Output is larger than source. Re-encoding with strict size cap...

  set "DURRAW="
  for /f %%D in ('ffprobe -v error -show_entries format^=duration -of default^=noprint_wrappers^=1:nokey^=1 "!OUT!" 2^>nul') do set "DURRAW=%%D"
  if not defined DURRAW set "DURRAW=1"

  set "VBKPS=2500"
  for /f %%B in ('powershell -NoProfile -Command "$in=[double](!TOTALBYTES!);$dur=[double](!DURRAW!);if($dur -lt 1){$dur=1};$target=$in*0.98;$abits=$dur*192000;$v=[math]::Floor((($target*8)-$abits)/$dur/1000);if($v -lt 900){$v=900};[int]$v"') do set "VBKPS=%%B"

  if exist "!TMP_OUT!" del /q "!TMP_OUT!" >nul 2>&1
  del /q "!PASSLOG!-0.log" >nul 2>&1
  del /q "!PASSLOG!-0.log.mbtree" >nul 2>&1

  ffmpeg -y -hide_banner -loglevel error -stats ^
    -f concat -safe 0 -fflags +genpts -err_detect ignore_err -avoid_negative_ts make_zero -i "!LIST!" ^
    -map 0:v:0 -vf "!VFILTER!" ^
    -c:v libx264 -preset medium -b:v !VBKPS!k -maxrate !VBKPS!k -bufsize !VBKPS!k ^
    -pass 1 -passlogfile "!PASSLOG!" -an -f mp4 NUL

  ffmpeg -y -hide_banner -loglevel error -stats ^
    -f concat -safe 0 -fflags +genpts -err_detect ignore_err -avoid_negative_ts make_zero -i "!LIST!" ^
    -map 0:v:0 -map 0:a? -map 0:s? ^
    -vf "!VFILTER!" ^
    -c:v libx264 -preset medium -b:v !VBKPS!k -maxrate !VBKPS!k -bufsize !VBKPS!k ^
    -pass 2 -passlogfile "!PASSLOG!" ^
    -c:a aac -b:a 192k -ac 2 ^
    -c:s mov_text ^
    "!TMP_OUT!"

  if exist "!TMP_OUT!" move /y "!TMP_OUT!" "!OUT!" >nul
  del /q "!PASSLOG!-0.log" >nul 2>&1
  del /q "!PASSLOG!-0.log.mbtree" >nul 2>&1

  for %%O in ("!OUT!") do set "OUTBYTES=%%~zO"
  set "OVERSIZE2=0"
  for /f %%R in ('powershell -NoProfile -Command "$o=[int64](!OUTBYTES!);$i=[int64](!TOTALBYTES!); if($o -gt $i){'1'}else{'0'}"') do set "OVERSIZE2=%%R"
  if "!OVERSIZE2!"=="1" echo WARNING: Output is still slightly larger than input. Consider setting LONG_BYTES lower or reducing quality.
)

endlocal & exit /b 0
