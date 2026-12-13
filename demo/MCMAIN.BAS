10 REM NEXTMT MISSION CONTROL - DEMO SERVER (TASK 0)
20 REM Spawns MCSIM, MCNAV, MCNUM, then commands the
30 REM sim on ch 3 and receives its status on ch 0.
40 BORDER 0: PAPER 0: INK 6: BRIGHT 1: CLS
50 PRINT "NEXTMT MISSION CONTROL": PRINT
60 PRINT "SPAWNING SIMULATOR...  ";
70 LET s=TASK_N "1:MCSIM.TAP": PRINT "ID=";s
80 IF s>100 THEN PRINT "SPAWN FAILED ";s: STOP
90 PRINT "SPAWNING NAV STATION... ";
100 LET n=TASK_N "1:MCNAV.TAP": PRINT "ID=";n
110 IF n>100 THEN PRINT "SPAWN FAILED ";n: STOP
120 PRINT "SPAWNING TELEMETRY..... ";
130 LET m=TASK_N "1:MCNUM.TAP": PRINT "ID=";m
140 IF m>100 THEN PRINT "SPAWN FAILED ";m: STOP
150 REM smask addresses the sim, tmask = nav+num (the audience)
160 LET smask=1: FOR i=1 TO s: LET smask=smask+smask: NEXT i
170 LET tmask=0
180 LET b=1: FOR i=1 TO n: LET b=b+b: NEXT i: LET tmask=tmask+b
190 LET b=1: FOR i=1 TO m: LET b=b+b: NEXT i: LET tmask=tmask+b
200 IF tmask>255 THEN PRINT "TASK IDS TOO HIGH, REBOOT AND RETRY": STOP
210 PRINT "TELEMETRY MASK=";tmask;"  SIM MASK=";smask
220 REM hand the audience mask to the sim (it broadcasts to this)
230 SEND 3,tmask,smask
240 PRINT : PRINT "FLIP WITH THE DRIVE BUTTON TO VISIT:"
250 PRINT "NAV=ORBIT MAP  TELEMETRY=DATA  SIM=ENGINE"
260 REM no pauses: the blocking SEND/RECV handshake paces everything
270 REM mission loop -- endless
300 REM ---- mission loop ----
310 FOR f=1 TO 3
320 PRINT AT 10,0;"PHASE ";f;" DISPATCHED      "
330 SEND 3,f,smask
340 LET st=RECV 0
350 PRINT AT 11,0;"PHASE ";f;" DONE, ANGLE=";st;"  "
360 PRINT AT 12,0;: TASK_L
370 NEXT f
380 GOTO 310
