10 REM MTTEST - NextMT M4 regression suite. Run in task 0. CLEAN edition.
20 REM Put MTTEST.TAP MTCHLD.TAP MTIN.TAP in the SD root first, and a
30 REM copy of MTIN.TAP in the drive-1 card root too (drive-1 tests).
40 REM 0614xx readability pass: 10-step line numbers, named GOSUB
50 REM targets (sendcmd/readres/pow2/check/kmarkdance/scrollprevent/
60 REM hold the subroutine line numbers). A BASIC error in THIS
70 REM program reports against THIS numbering; MTCHLD keeps
80 REM its classic line numbers. Every kill test is DEFERRED to the
90 REM kill phase after the IPC tests; ids: a=1 keeper=2 child=3 victim=4.
95 REM 5c restructure (1218xx): every PAUSE 0 gate moved to the
96 REM interactive tail AFTER the summary (subroutines moved to 3000+);
97 REM the summary prints after savline kill so the count covers ALL
98 REM tests; scrollprevent CLSes every 18 verdicts.
100 LET sendcmd=3000: LET readres=3060: LET pow2=3110: LET check=3160: LET kmarkdance=3280: LET scrollprevent=3390
110 LET pass=0: LET fail=0: LET vc=0
120 PRINT "NextMT regression suite": PRINT
130 REM -- info selectors --
140 POKE 23296,1: LET got=USR 1294: LET t$="info whoami=0": LET want=0: GOSUB check
150 POKE 23296,2: LET got=USR 1294: LET t$="info screen=0": LET want=0: GOSUB check
160 REM -- create / masks --
170 LET a=USR 1264: LET t$="create a=1": LET want=1: LET got=a: GOSUB check
180 POKE 23296,3: LET got=USR 1294: LET t$="existing mask=3": LET want=3: GOSUB check
190 REM -- switch --
200 POKE 23296,a: LET got=USR 1274: LET t$="switch to a": LET want=a: GOSUB check
210 POKE 23296,2: LET got=USR 1294: LET t$="screen=a": LET want=a: GOSUB check
220 POKE 23296,0: LET got=USR 1274: LET t$="switch back": LET want=0: GOSUB check
230 POKE 23296,9: LET got=USR 1274: LET t$="switch bad=FF03": LET want=65283: GOSUB check
240 POKE 23296,7: LET got=USR 1294: LET t$="lasterr switch=3": LET want=3: GOSUB check
250 REM -- pause / resume --
260 POKE 23296,a: LET got=USR 1304: LET t$="pause a": LET want=a: GOSUB check
270 POKE 23296,5: LET got=USR 1294: LET t$="paused mask": LET id=a: GOSUB pow2: LET want=w: GOSUB check
280 POKE 23296,4: LET got=USR 1294: LET t$="running mask=1": LET want=1: GOSUB check
290 POKE 23296,a: LET got=USR 1304: LET t$="pause again=FF03": LET want=65283: GOSUB check
300 POKE 23296,9: LET got=USR 1304: LET t$="pause bad=FF03": LET want=65283: GOSUB check
310 POKE 23296,0: LET got=USR 1304: LET t$="pause screenowner=FF03": LET want=65283: GOSUB check
320 POKE 23296,a: LET got=USR 1314: LET t$="resume a": LET want=a: GOSUB check
330 POKE 23296,5: LET got=USR 1294: LET t$="paused clear=0": LET want=0: GOSUB check
340 REM -- keeper task so 2-party blocking IPC cannot lock out --
350 LET k=USR 1264: LET t$="create keeper=2": LET want=2: LET got=k: GOSUB check
360 REM -- ipc error modes (31KM 4l: any task may use any channel) --
370 POKE 23296,8: POKE 23297,1: POKE 23298,0: POKE 23299,0: LET got=USR 1324: LET t$="ipc xhalf post=8": LET want=8: GOSUB check
380 POKE 23296,0: POKE 23297,1: POKE 23298,1: POKE 23299,0: LET got=USR 1324: LET t$="ipc selfmask=FF03": LET want=65283: GOSUB check
390 POKE 23296,0: POKE 23297,1: POKE 23298,64: POKE 23299,0: LET got=USR 1324: LET t$="ipc badtarget=FF03": LET want=65283: GOSUB check
400 REM -- spawn_run error: empty f$ --
410 LET f$="": LET got=USR 1344: LET t$="spawn empty f$=FF07": LET want=65287: GOSUB check
420 POKE 23296,7: LET got=USR 1294: LET t$="lasterr spawn=7": LET want=7: GOSUB check
430 REM -- spawn child (load+autorun of MTCHLD.TAP) --
440 LET f$="0:MTCHLD.TAP": LET ch=USR 1344: LET t$="spawn child=3": LET want=3: LET got=ch: GOSUB check
450 REM child blocks on ch1 read right away -> blocked mask
460 PAUSE 50: REM -- give child some time to start --
470 POKE 23296,6: LET got=USR 1294: LET t$="blocked mask": LET id=ch: GOSUB pow2: LET want=w: GOSUB check
480 REM -- ipc roundtrip: cmd 1 -> 42 --
490 LET c=1: GOSUB sendcmd: GOSUB readres: LET t$="ipc roundtrip=42": LET want=42: LET got=r: GOSUB check
491 REM -- 4g/4h: the SEND/RECV keywords (MOVE/VERIFY retired); --
492 REM -- same cells and kernel paths as USR 1324/1334, and the -- 
493 REM -- child id is 3, so the publish mask stays 2^3 = 8 --
494 SEND 1,1,8
495 LET got=RECV 0: LET t$="kw roundtrip=42": LET want=42: GOSUB check
496 SEND 1,6,8
497 LET got=RECV 0: LET t$="kw whoami=3": LET want=3: GOSUB check
498 REM -- 4l: cross-half keyword tests (guard retired, 16-bit masks) --
499 REM mask $0100 addresses task 8, which does not exist -> badtarget
500 SEND 9,1,256
501 POKE 23296,7: LET got=USR 1294: LET t$="kw xhalf badt=3": LET want=3: GOSUB check
502 REM child cmd 17: cross-half publish on ch 9 (the child blocks on
503 REM it) -- our RECV 9 wakes with the data: a full cross-half rtrip
504 LET c=17: GOSUB sendcmd
505 LET got=RECV 9: LET t$="kw xhalf rtrip=77": LET want=77: GOSUB check
506 REM -- ipc repeat probe: 3 more roundtrips (degradation check) --
507 FOR j=1 TO 3
508 LET c=1: GOSUB sendcmd: GOSUB readres
509 LET t$="ipc repeat=42": LET want=42: LET got=r: GOSUB check
510 NEXT j
550 REM -- child whoami probe: cmd 6 -> 3 --
560 LET c=6: GOSUB sendcmd
570 GOSUB readres: LET t$="child whoami=3": LET want=3: LET got=r: GOSUB check
580 REM -- cmd 7: the child posts its own PEEK of the param cell
590 REM (want 1), then the whoami HIGH BYTE (0 = healthy id 3)
600 LET c=7: GOSUB sendcmd
610 GOSUB readres: LET t$="cmd7 peek=1": LET want=1: LET got=r: GOSUB check
620 GOSUB readres: LET t$="cmd7 whob=0": LET want=0: LET got=r: GOSUB check
630 REM -- blocked-read wake: cmd 3, child then blocks on ch2 --
640 LET c=3: GOSUB sendcmd
650 POKE 23296,6: LET got=USR 1294: LET t$="still blocked": LET id=ch: GOSUB pow2: LET want=w: GOSUB check
660 REM ch2 publish mask = the child's bit (2^ch) -- computed, not
670 REM hardcoded (the keeper is id 2)
680 POKE 23296,2: POKE 23297,7: LET id=ch: GOSUB pow2: POKE 23298,w: POKE 23299,0: LET x=USR 1324
690 GOSUB readres: LET t$="child woke=99": LET want=99: LET got=r: GOSUB check
700 REM ===== KILL PHASE (deferred; zero kills ran above) =====
710 REM every remaining failure is the kernel, not the tooling
720 REM -- kill error modes --
730 POKE 23296,9: LET got=USR 1284: LET t$="kill bad=FF03": LET want=65283: GOSUB check
740 POKE 23296,0: LET got=USR 1284: LET t$="kill self=FF03": LET want=65283: GOSUB check
750 REM -- create the sacrificial victim FIRST (id 4: a=1 keeper=2
760 REM child=3 all alive), THEN kill a -- if a died first the
770 REM victim would reuse slot 1 and MTCHLD's cmd-9 target would miss
780 LET v=USR 1264: LET t$="create victim=4": LET want=4: LET got=v: GOSUB check
790 REM -- kill task a (the first REAL kill of the run) --
800 POKE 23296,a: LET got=USR 1284: LET t$="kill a": LET want=a: GOSUB check
810 POKE 23296,3: LET got=USR 1294: LET t$="existing=29": LET want=29: GOSUB check
820 POKE 23296,a: LET got=USR 1284: LET t$="kill gone=FF03": LET want=65283: GOSUB check
830 REM -- cmd 8 (child refuses kill of nonexistent 9, marker 88) --
840 LET c=8: GOSUB sendcmd
850 GOSUB readres: LET t$="cmd8 killnoex=88": LET want=88: LET got=r: GOSUB check
860 REM -- the self-kill ladder: wake marker, self-kill, const marker --
870 LET c=12: GOSUB sendcmd: GOSUB readres: LET t$="cmd12 wake=121": LET want=121: LET got=r: GOSUB check: GOSUB readres: LET t$="cmd12 selfk+const=122": LET want=122: LET got=r: GOSUB check
880 LET c=13: GOSUB sendcmd: GOSUB readres: LET t$="cmd13 wake=131": LET want=131: LET got=r: GOSUB check: GOSUB readres: LET t$="cmd13 selfk+kval=132": LET want=132: LET got=r: GOSUB check
890 LET c=15: GOSUB sendcmd: GOSUB readres: LET t$="cmd15 wake=151": LET want=151: LET got=r: GOSUB check: GOSUB readres: LET t$="cmd15 otherk+kval=152": LET want=152: LET got=r: GOSUB check
900 LET c=14: GOSUB sendcmd: FOR i=1 TO 11: GOSUB readres: NEXT i: GOSUB readres: LET t$="cmd14 storm+selfk+const=172": LET want=172: LET got=r: GOSUB check
910 REM -- cmd 2: m1/n1 markers, refused self-kill, the kmark --
920 LET c=2: GOSUB sendcmd
930 GOSUB readres: LET t$="cmd2 m1=4": LET want=4: LET got=r: GOSUB check
940 GOSUB readres: LET t$="cmd2 n1=1": LET want=1: LET got=r: GOSUB check
950 GOSUB kmarkdance: REM the kmark read + verdict (the view-flip is retired -- see the kmarkdance REM)
960 REM -- cmd 9: the child really kills the victim, posts 99 --
970 LET c=9: GOSUB sendcmd
980 GOSUB readres: LET t$="cmd9 realkill=99": LET want=99: LET got=r: GOSUB check
990 POKE 23296,3: LET got=USR 1294: LET t$="victim gone=13": LET want=13: GOSUB check
1000 REM -- cat tap + info selectors --
1010 LET n=USR 1477: POKE 23296,8: LET s=USR 1294
1020 IF n>0 THEN IF n<17 THEN IF s>127 THEN PRINT "PASS cat count=";n;" sdstat=";s: LET pass=pass+1: GOTO 1040
1030 PRINT "FAIL cat n=";n;" sdstat=";s: LET fail=fail+1
1040 POKE 23296,0: LET got=USR 1294: LET t$="info x0=FF02": LET want=65282: GOSUB check
1050 POKE 23296,20: LET got=USR 1294: LET t$="info x20=FF02": LET want=65282: GOSUB check
1060 POKE 23296,7: LET got=USR 1294: LET t$="lasterr info=2": LET want=2: GOSUB check
1070 LET f$="": POKE 23296,255: POKE 23297,0: POKE 23327,0: LET got=USR 1364: LET t$="save badname=FF07": LET want=65287: GOSUB check
1075 REM 6aa: a 9-char base never truncates silently -- k_name_arg refuses
1076 LET f$="1:NINECHARS": POKE 23296,255: POKE 23297,0: POKE 23327,0: LET got=USR 1364: LET t$="save 9char=FF07": LET want=65287: GOSUB check
1080 POKE 23296,7: LET got=USR 1294: LET t$="lasterr badname=7": LET want=7: GOSUB check
1090 REM -- drive 1 (second SD card): CAT round trip --
1100 POKE 23296,20: POKE 23297,1: LET got=USR 1294: LET t$="select d1 prev=0": LET want=0: GOSUB check
1110 POKE 23296,21: LET got=USR 1294: LET t$="sd write selftest=0": LET want=0: GOSUB check
1120 POKE 23296,22: LET got=USR 1294: LET t$="fat cycle selftest=0": LET want=0: GOSUB check
1130 POKE 23347,0: POKE 23297,255: POKE 23296,23: LET got=USR 1294: LET t$="tap build selftest=0": LET want=0: GOSUB check
1140 LET n=USR 1477: POKE 23296,8: LET s=USR 1294
1150 IF n>0 THEN IF n<17 THEN IF s>127 THEN PRINT "PASS cat1 count=";n;" sdstat=";s: LET pass=pass+1: GOTO 1170
1160 PRINT "FAIL cat1 n=";n;" sdstat=";s: LET fail=fail+1
1170 POKE 23296,20: POKE 23297,0: LET got=USR 1294: LET t$="select d0 prev=1": LET want=1: GOSUB check
1180 REM -- 1e phase C: SAVE/LOAD DATA keyword round trip (drive 1) --
1190 DIM d(5): FOR i=1 TO 5: LET d(i)=i*7: NEXT i: SAVE "1:DTSTN" DATA d()
1200 DIM e$(3,2): LET e$(1)="AB": LET e$(2)="CD": LET e$(3)="EF": SAVE "1:DTSTC" DATA e$()
1210 FOR i=1 TO 5: LET d(i)=0: NEXT i: LOAD "1:DTSTN" DATA d(): LET got=d(1): LET want=7: LET t$="data d1=7": GOSUB check
1220 LET got=d(5): LET want=35: LET t$="data d5=35": GOSUB check
1230 FOR i=1 TO 3: LET e$(i)="ZZ": NEXT i: LOAD "1:DTSTC" DATA e$()
1240 IF e$(1)="AB" AND e$(2)="CD" AND e$(3)="EF" THEN PRINT "PASS data e$=ABCDEF": LET pass=pass+1: GOTO 1260
1250 PRINT "FAIL data e$ got ";e$(1);e$(2);e$(3): LET fail=fail+1
1260 LOAD "1:DTSTN" DATA q(): LET got=q(3): LET want=21: LET t$="data q3=21 new array": GOSUB check
1270 REM -- 1e phases A+B: SAVE/LOAD CODE + SCREEN$ keyword round trips (drive 1) --
1280 POKE 16509,17: POKE 16510,68: SAVE "1:DTSTX" CODE 16509,2
1290 POKE 16509,0: POKE 16510,0: LOAD "1:DTSTX" CODE 16509,2: LET got=PEEK 16509: LET c2=PEEK 16510
1300 LET want=17: LET t$="code peek1=17": GOSUB check
1310 LET got=c2: LET want=68: LET t$="code peek2=68": GOSUB check: POKE 16509,0: POKE 16510,0
1320 POKE 16384,85: SAVE "1:DTSTS" SCREEN$
1330 POKE 16384,0: LOAD "1:DTSTS" SCREEN$: LET got=PEEK 16384: LET want=85: LET t$="screen peek=85": GOSUB check
1340 POKE 16384,0: REM clean the witness block off the top-left corner
1350 REM -- kill the child: it stays alive through the automated phase --
1360 POKE 23296,ch: LET got=USR 1284: LET t$="kill child": LET want=ch: GOSUB check
1370 POKE 23296,3: LET got=USR 1294: LET t$="existing=5": LET want=5: GOSUB check
1380 REM -- 4c: the TASK_N function's own contracts --
1390 REM bad drive digit in the d: prefix: silent $FF00|8 (ERR_NODRIVE,
1400 REM drv_parse's report-O class), no card access, code in lasterr
1410 LET tb=TASK_N"9:": LET t$="task_n bad drive=FF08": LET want=65288: LET got=tb: GOSUB check
1420 POKE 23296,7: LET got=USR 1294: LET t$="lasterr task_n=8": LET want=8: GOSUB check
1430 REM bare form: exactly USR 1264's create (lowest free id = 1 --
1440 REM the saver now spawns at the very END, so slot 1 is free here)
1450 LET tb=TASK_N: LET t$="task_n bare=1": LET want=1: LET got=tb: GOSUB check
1460 POKE 23296,tb: LET t$="kill task_n bare": LET want=tb: LET got=USR 1284: GOSUB check
1461 REM -- 10c: the K_INFO keyword (MERGE retired): LET e=K_INFO x is
1462 REM exactly the POKE 23296,x: LET e=USR 1294 idiom as one function
1463 REM call (the operand staged into the $5B00 selector cell, then
1464 REM the fn 5 path; failures return $FF00|code as values, no report)
1465 LET got=K_INFO 1: LET t$="kinfo whoami=0": LET want=0: GOSUB check
1466 LET got=K_INFO 0: LET t$="kinfo badsel=FF02": LET want=65282: GOSUB check
1467 REM a fresh bad-drive spawn sets lasterr=8, read back via the keyword
1468 LET tb=TASK_N"9:": LET got=K_INFO 7: LET t$="kinfo lasterr=8": LET want=8: GOSUB check
1469 POKE 23296,3: LET want=USR 1294: LET got=K_INFO 3: LET t$="kinfo mask=usr route": GOSUB check
1470 REM -- 4d: the TASK_C keyword (CLOSE # retired; 1=end 2=pause --
1480 REM -- 3=resume 4=show screen; failures silent, lasterr) --
1490 LET tc=TASK_N: LET t$="tc setup bare=1": LET want=1: LET got=tc: GOSUB check
1500 LET id=tc: GOSUB pow2: POKE 23296,5: LET pm=USR 1294: POKE 23296,3: LET lm=USR 1294
1510 TASK_C tc,2
1520 POKE 23296,5: LET got=USR 1294: LET t$="tc paused bit": LET want=pm+w: GOSUB check
1530 TASK_C tc,3
1540 POKE 23296,5: LET got=USR 1294: LET t$="tc resumed": LET want=pm: GOSUB check
1550 TASK_C tc,4
1560 POKE 23296,2: LET got=USR 1294: LET t$="tc screen shown": LET want=tc: GOSUB check
1570 TASK_C 0,4
1580 POKE 23296,2: LET got=USR 1294: LET t$="tc screen back=0": LET want=0: GOSUB check
1590 TASK_C tc,5
1600 POKE 23296,7: LET got=USR 1294: LET t$="tc badstate=3": LET want=3: GOSUB check
1610 TASK_C tc,2
1620 POKE 23296,5: LET got=USR 1294: LET t$="tc paused again": LET want=pm+w: GOSUB check
1630 TASK_C 20,2
1640 POKE 23296,7: LET got=USR 1294: LET t$="tc badid=2": LET want=2: GOSUB check
1650 POKE 23296,5: LET got=USR 1294: LET t$="tc unaffected": LET want=pm+w: GOSUB check
1660 TASK_C tc,1
1670 POKE 23296,3: LET got=USR 1294: LET t$="tc killed": LET want=lm-w: GOSUB check
1680 TASK_C tc,1
1690 POKE 23296,7: LET got=USR 1294: LET t$="tc rekill=3": LET want=3: GOSUB check
1700 REM -- 4f: the TASK_L keyword (LLIST retired): the listing is a --
1710 REM -- CAT-style full-screen print (CL_ALL, from the top); the --
1720 REM -- plate cells witness the flight: cursor $80xx, line 0, count --
1730 TASK_L
1740 LET got=PEEK 23522: LET t$="tl cursor hi=128": LET want=128: GOSUB check
1750 LET got=PEEK 23521: LET t$="tl cursor lo=1": LET want=1: GOSUB check
1760 LET got=PEEK 23296: LET t$="tl line0 d1=48": LET want=48: GOSUB check
1770 LET got=PEEK 23297: LET t$="tl line0 d2=48": LET want=48: GOSUB check
1780 LET got=PEEK 23298: LET t$="tl line0 sp=32": LET want=32: GOSUB check
1790 LET got=PEEK 23299: LET t$="tl line0 S=83": LET want=83: GOSUB check
1800 REM the kernel zeroes the first byte of the first empty line
1810 REM slot: counting stops there, stale CAT bytes never leak in
1820 LET nb=0: LET p=1
1830 FOR i=0 TO 15: IF p<>0 THEN LET p=PEEK (23296+i*12): IF p<>0 THEN LET nb=nb+1
1840 NEXT i
1850 POKE 23296,3: LET em=USR 1294
1860 LET want=0
1870 FOR j=15 TO 0 STEP -1: LET id=j: GOSUB pow2: IF em>=w THEN LET want=want+1: LET em=em-w
1880 NEXT j
1890 LET got=nb: LET t$="tl lines=existing": GOSUB check
1900 REM -- 10a: SAVE ... LINE n: save mttest itself with the auto-start
1910 REM at line 1951; the first run saves and jumps over the beacon,
1920 REM and a spawned child that loads the file must RUN from 1951
1930 REM (the TAP header param1) and post 128 back to task 0 on
1940 REM channel 15 -- the round trip proves the header carries the line
1950 SAVE "1:MTLN" LINE 1951: GOTO 1952
1951 SEND 15,128,1: STOP: REM the auto-start beacon (skipped above)
1952 LET sv=TASK_N"1:MTLN.TAP"
1953 LET got=RECV 15: LET t$="savline beacon=128": LET want=128: GOSUB check
1954 POKE 23296,sv: LET t$="savline kill": LET want=sv: LET got=USR 1284: GOSUB check
1960 REM -- summary (5c): after savline kill, so the count covers ALL --
1970 PRINT: PRINT "PASS:";pass;" FAIL:";fail
1980 IF fail=0 THEN PRINT "ALL TESTS PASSED"
1990 REM ===== 5c INTERACTIVE TAIL: every user gate lives below here =====
2000 REM -- 3a: a failed keyword SAVE must raise report R: spawn a fresh
2010 REM child (id 1: the lowest free slot after the kills); it posts
2020 REM its ready marker, then runs SAVE "1:" (the empty name after
2030 REM the drive prefix is refused) -- the ROM must park it at
2040 REM report R "Save error" on its own plate (a silent pass = the
2050 REM old bug: the child prints its broken-marker line instead).
2060 REM 31JS 4c: the spawn is the TASK_N keyword function ($D3, the
2070 REM same fn-11 kernel path as USR 1344, name inline from the
2080 REM evaluated string expression instead of f$)
2090 LET sv=TASK_N"0:MTCHLD.TAP": LET t$="spawn saver=1": LET want=1: LET got=sv: GOSUB check
2100 PAUSE 50: REM -- the saver starts, blocks on its ch1 read --
2110 LET ch=sv: LET c=16: GOSUB sendcmd: GOSUB readres: LET t$="saver ready=165": LET want=165: LET got=r: GOSUB check
2120 PRINT "saver parks at F Invalid file name (DRIVE to check): PRESS ANY KEY"
2130 PAUSE 0
2140 REM -- keyword CAT prints the SD root listing, then final LOAD --
2150 PRINT "PRESS ANY KEY: CAT (SD root listing) follows"
2160 PAUSE 0
2170 CAT 0
2180 PRINT "PRESS ANY KEY: keyword LOAD MTIN.TAP next (expect LOAD-IN-OK)"
2190 PAUSE 0
2200 LOAD "0:MTIN.TAP"
3000 REM ----------------------------------------
3010 REM sendcmd: publish command c on ch1 to the child, mask = 2^ch
3020 REM (31KM 4l: the mask is 16-bit -- hi cell poked 0, the child
3025 REM id never reaches 8)
3030 LET m=1: FOR i=1 TO ch: LET m=m*2: NEXT i
3040 POKE 23296,1: POKE 23297,c: POKE 23298,m: POKE 23299,0: LET x=USR 1324
3050 RETURN
3060 REM ----------------------------------------
3070 REM readres: read the result byte on ch0 into r
3080 REM ----------------------------------------
3090 POKE 23296,0: LET r=USR 1334
3100 RETURN
3110 REM ----------------------------------------
3120 REM pow2: w = 2^id
3130 REM ----------------------------------------
3140 LET w=1: FOR i=1 TO id: LET w=w*2: NEXT i
3150 RETURN
3160 REM ----------------------------------------
3170 REM check: t$=name, got, want -> verdict + counts (scroll-safe)
3180 REM ----------------------------------------
3190 GOSUB scrollprevent
3200 IF got=want THEN PRINT "PASS ";t$: LET pass=pass+1: RETURN
3210 PRINT "FAIL ";t$;" got ";got;" want ";want: LET fail=fail+1: RETURN
3220 REM ----------------------------------------
3230 REM switchchild (RETIRED): the old dance flipped the view to the
3240 REM child before the kmark read, but a switch only succeeds while
3250 REM the child is RUNNING: its cmd2 flight 260-290 is ~15
3260 REM statements, and once it parks in the kmark publish a BLOCKED
3270 REM target refuses the switch -- so the spin was a one-shot race
3280 REM that deadlocked whenever it lost (0614xx, the bracket build
3290 REM tipped it). The view-flip lives on in the debug suite (MTTD).
3300 REM ----------------------------------------
3310 REM ----------------------------------------
3320 REM kmarkdance: the child's post-kill proof of life -- the kmark
3330 REM read (blocks in crash runs), then the verdict
3340 REM ----------------------------------------
3350 GOSUB readres
3360 LET t$="cmd2 kmark=13": LET want=13: LET got=r: GOSUB check
3370 RETURN
3390 REM ----------------------------------------
3400 REM scrollprevent: CLS every 18 verdicts, never a Scroll? stall
3410 REM ----------------------------------------
3420 LET vc=vc+1: IF vc<=18 THEN RETURN
3430 LET vc=1: CLS: RETURN
