P       EQU     1
N       EQU     2
Z       EQU     0
LCOM    EQU     H'02'           LOGICAL COMPARE
CAR     EQU     H'01'           CARRY
SENS    EQU     H'80'           SENSE
FLAG    EQU     H'40'           FLAG
II      EQU     H'20'           INTERRUPT INHIB
IDC     EQU     H'20'           INTER DIGIT CAR
OVF     EQU     H'04'           OVERFLOW
R0      EQU     0
R1      EQU     1
R2      EQU     2
R3      EQU     3
UN      EQU     3
EQ      EQU     0
LT      EQU     2
GT      EQU     1
WC      EQU     H'08'
RS      EQU     H'10'
SPAC    EQU     H'20'
BMAX    EQU     1               NO. BKPTS - 1
DELE    EQU     H'7F'
CR      EQU     13
LF      EQU     10
BLEN    EQU     20
STAR    EQU     A':'
*
        ORG     0
INIT    LODI,R3 63              ZERO MARK VECTOR AND COM
        EORZ    R0
AINI    STRA,R0 COM,R3,-
        BRNR,R3 AINI
        LODI,R0 H'77'
        STRA,R0 XGOT            LOAD THE RAM CODE TO SET PSL
        LODI,R0 H'1B'
        STRA,R0 XGOT+2
        LODI,R0 H'80'
        STRA,R0 XGOT+3
        BCTR,UN MBUG
VEC     ACON    BK01            BREAKPOINT VECTOR
        ACON    BK02
*
*
*
EBUG    LODI,R0 A'?'            ERROR RETURN FOR ALL ROUTINES
        BSTA,UN COUT
MBUG    CPSL    H'FF'           START OF CMD LOOP, RESET PSL
        BSTA,UN CRLF
        LODI,R0 A'*'
        BSTA,UN COUT
        BSTR,UN LINE            DONT CARE IF THERE IS CR OR LF
        EORZ    R0
        STRA,R0 BPTR
        LODA,R0 BUFF
        COMI,R0 A'A'
        BCTA,EQ ALTE
        COMI,R0 A'B'
        BCTA,EQ BKPT
        COMI,R0 A'C'
        BCTA,EQ CLR
        COMI,R0 A'D'
        BCTA,EQ DUMP
        COMI,R0 A'G'
        BCTA,EQ GOTO
        COMI,R0 A'L'
        BCTA,EQ LOAD
        COMI,R0 A'S'
        BCTA,EQ SREG
        BCTA,UN EBUG
*
*
LINE    LODI,R3 -1
        STRA,R3 BPTR
LLIN    COMI,R3 BLEN
        BCTR,EQ ELIN            ON BUFFER OVERFLOW FORCE CR
        BSTA,UN CHIN            GET CHAR
        COMI,R0 DELE
        BCFR,EQ ALIN
        COMI,R3 -1              ECHO AND BACK PTR
        BCTR,EQ LLIN
        LODA,R0 BUFF,R3
        BSTA,UN COUT
        SUBI,R3 1
        BCTR,UN LLIN
ALIN    COMI,R0 CR
        BCFR,EQ BLIN
ELIN    LODI,R1 1
CLIN    LODZ    R3
        BCTR,N  DLIN
        ADDI,R1 2
DLIN    STRA,R1 CODE
        STRA,R3 CNT
CRLF    LODI,R0 CR
        BSTA,UN COUT
        LODI,R0 LF
        BSTA,UN COUT
        RETC,UN
BLIN    LODI,R1 2
        COMI,R0 LF
        BCTR,EQ CLIN
        STRA,R0 BUFF,R3,+       STORE CHAR AND ECHO
        BSTA,UN COUT
        BCTA,UN LLIN
*
*
STRT    STRA,R1 TEMP
        STRA,R2 TEMP+1
        RETC,UN
*
ALTE    BSTA,UN GNUM
LALT    BSTR,UN STRT
        BSTA,UN BOUT
        LODA,R1 TEMP+1
        BSTA,UN BOUT
        BSTA,UN FORM
        LODA,R1 *TEMP           DISPLAY CONTENT
        BSTA,UN BOUT
        BSTA,UN FORM
        BSTA,UN LINE
        LODA,R0 CODE
        COMI,R0 2
        BCTA,LT MBUG
        BCTR,EQ DALT
CALT    STRA,R0 TEMR
        BSTA,UN GNUM
        STRA,R2 *TEMP           UPDATE CONTENTS
        LODA,R0 TEMR
        COMI,R0 4
        BCFA,EQ MBUG
DALT    LODI,R2 1               INCR CURRENT ADDRESS
        ADDA,R2 TEMP+1
        LODI,R1 0
        PPSL    WC
        ADDA,R1 TEMP
        CPSL    WC
        BCTA,UN LALT
*
SREG    BSTA,UN GNUM            GET INDEX OF REG
LSRE    COMI,R2 8               CHECK RANGE
        BCTA,GT EBUG
        STRA,R2 TEMR
        LODA,R0 COM,R2          DISPLAY CONTENTS
        STRZ    R1
        BSTA,UN BOUT
        BSTA,UN FORM
        BSTA,UN LINE
        LODA,R0 CODE
        COMI,R0 2
        BCTA,LT MBUG            CR
        BCTR,EQ CSRE            LF
ASRE    STRA,R0 TEMQ            UPDATE CONTENTS, THEN CR OR LF
        BSTA,UN GNUM
        LODZ    R2
        LODA,R2 TEMR
        STRA,R0 COM,R2
        COMI,R2 8               MUST UPDATE PSW LOWER IN RAM
        BCFR,EQ BSRE
        STRA,R0 XGOT+1
BSRE    LODA,R0 TEMQ
        COMI,R0 3
        BCTA,EQ MBUG
CSRE    LODA,R2 TEMR
        ADDI,R2 1
        BCTA,UN LSRE
*
GOTO    BSTA,UN GNUM
        BSTA,UN STRT            PUT ADDR IN RAM
        LODA,R0 COM+7
        LPSU
        LODA,R1 COM+1           BANK ZERO
        LODA,R2 COM+2
        LODA,R3 COM+3
        PPSL    RS              BANK ONE
        LODA,R1 COM+4
        LODA,R2 COM+5
        LODA,R3 COM+6
        LODA,R0 COM
        CPSL    H'FF'
        BCTA,UN XGOT            AND BCTA,UN TEMP
*
*
BK01    STRA,R0 COM             ENTRY FOR BKPT-1 VIA VEC
        SPSL
        STRA,R0 COM+8
        STRA,R0 XGOT+1          IN RAM FOR REG RESTORE
        LODI,R0 0               BKPT INDEX
        BCTR,UN BKEN
BK02    STRA,R0 COM             ENTRY FOR BKPT-2
        SPSL
        STRA,R0 COM+8
        STRA,R0 XGOT+1          IN RAM FOR REG RESTORE
        LODI,R0 1
BKEN    STRA,R0 TEMR
        SPSU
        STRA,R0 COM+7
        PPSL    RS
        STRA,R1 COM+4
        STRA,R2 COM+5
        STRA,R3 COM+6
        CPSL    RS+WC           FORCE TO BANK ZERO
        STRA,R1 COM+1
        STRA,R2 COM+2
        STRA,R3 COM+3
        LODA,R2 TEMR
        BSTR,UN CLBK
        LODA,R1 TEMP            PRINT BKPT ADDR
        BSTA,UN BOUT
        LODA,R1 TEMP+1
        BSTA,UN BOUT
        BCTA,UN MBUG
*
*
CLBK    EORZ    R0
        STRA,R0 MARK,R2
        LODA,R0 HADR,R2
        STRA,R0 TEMP
        LODA,R0 LADR,R2
        STRA,R0 TEMP+1
        LODA,R0 HDAT,R2
        STRA,R0 *TEMP
        LODA,R0 LDAT,R2
        LODI,R3 1
        STRA,R0 *TEMP,R3
        RETC,UN
*
*
*
CLR     BSTR,UN NOK
        LODA,R0 MARK,R2         CLEAR IT IF SET
        BCTA,Z  EBUG
        BSTR,UN CLBK
        BCTA,UN MBUG
NOK     BSTA,UN GNUM            CHECK RANGE ON BKPT NUMB
        SUBI,R2 1
        BCTA,N  ABRT
        COMI,R2 BMAX
        BCTA,GT ABRT
        RETC,UN
BKPT    BSTR,UN NOK             SET BKPT AND CLR ANY EXSTG
        LODA,R0 MARK,R2
        BSFA,Z  CLBK            CLEAR EXISTING
        STRA,R2 TEMR
        BSTA,UN GNUM            GET BKPT ADDR
        BSTA,UN STRT            SUBR TO STORE R1-R2 INTO TEMP
        LODA,R3 TEMR
        LODZ    R2
        STRA,R0 LADR,R3
        LODZ    R1
        STRA,R0 HADR,R3
        LODA,R0 *TEMP           SAVE CONTENTS
        STRA,R0 HDAT,R3
        LODI,R1 H'9B'           ZBRR
        STRA,R1 *TEMP
        LODI,R2 1
        LODA,R0 *TEMP,R2
        STRA,R0 LDAT,R3
        LODA,R0 DISP,R3
        STRA,R0 *TEMP,R2
        LODI,R0 -1
        STRA,R0 MARK,R3
        BCTA,UN MBUG
DISP    DATA    VEC+H'80'
        DATA    VEC+H'80'+2
*
*
BIN     BSTA,UN CHIN
        BSTR,UN LKUP
        RRL,R3
        RRL,R3
        RRL,R3
        RRL,R3
        STRA,R3 TEMS
        BSTA,UN CHIN
        BSTR,UN LKUP
        IORA,R3 TEMS
        LODZ    R3
        STRZ    R1
        BSTR,UN CBCC
        RETC,UN
*
CBCC    LODZ    R1
        EORA,R0 BCC
        RRL,R0
        STRA,R0 BCC
        RETC,UN
*
LKUP    LODI,R3 16
ALKU    COMA,R0 ANSI,R3,-
        RETC,EQ
        COMI,R3 1
        BCFR,LT ALKU
*
*
ABRT    LODA,R0 COM+7
        IORI,R0 H'40'
        LPSU
        BCTA,UN EBUG
ANSI    DATA    A'0123456789ABCDEF'
*
BOUT    STRA,R1 TEMS
        BSTR,UN CBCC
        RRR,R1
        RRR,R1
        RRR,R1
        RRR,R1
        ANDI,R1 H'0F'
        LODA,R0 ANSI,R1
        BSTA,UN COUT
        LODA,R1 TEMS
        ANDI,R1 H'0F'
        LODA,R0 ANSI,R1
        BSTA,UN COUT
        RETC,UN
*
*
* ---- 2651 PCI VERSION : CHIN and COUT use the serial port instead of SENSE / FLAG ----
*
* The 2651 is memory mapped at the top of the 32K address space (A1:A0 = address bits 1:0) :
*   7FFC  RHR (read) / THR (write)     7FFD  status register
*   7FFE  MR1, then MR2                7FFF  command register
* An absolute address of an instruction is only 13 bits, so the registers are reached
* with the indirect addressing, through the 4 pointers at the end of this block.
* Status register : bit 0 = TXRDY, bit 1 = RXRDY (2651 data sheet, table 8).
*
* CHIN and COUT keep the addresses of the original PIPBUG (0286 and 02B4), and
* everything after them keeps its address, so the other routines and MicroWorld BASIC
* (which calls 0286 and 02B4) do not change.
*
CHIN    PPSL    RS
        BSTR,UN SINI            INITIALISE THE 2651 IF NEEDED
CHWT    LODA,R0 *PSTA           WAIT FOR A CHARACTER (RXRDY)
        ANDI,R0 H'02'
        BCTR,EQ CHWT
        LODA,R0 *PRHR           GET IT (THIS CLEARS RXRDY)
        ANDI,R0 H'7F'           DELETE PARITY BIT
        CPSL    RS
        RETC,UN
*
* SINI : PROGRAM THE 2651 IF ITS COMMAND REGISTER IS NOT 27 (IT IS 00 AFTER A RESET)
SINI    LODA,R0 *PCMD           READ CR (THIS ALSO POINTS TO MR1)
        COMI,R0 H'27'
        RETC,EQ                 ALREADY DONE
        LODI,R0 H'4E'           MR1 : 1 STOP BIT, NO PARITY, 8 BITS, 16X CLOCK
        STRA,R0 *PMOD
        LODI,R0 H'3E'           MR2 : INTERNAL CLOCK, 9600 BAUD
        STRA,R0 *PMOD
        LODI,R0 H'27'           CR : RTS, RXEN, DTR, TXEN
        STRA,R0 *PCMD
        RETC,UN
*
        ORG     H'02B4'
COUT    PPSL    RS
        STRZ    R1              SAVE THE CHARACTER
        BSTR,UN SINI
COWT    LODA,R0 *PSTA           WAIT UNTIL THE TRANSMITTER IS READY (TXRDY)
        ANDI,R0 H'01'
        BCTR,EQ COWT
        LODZ    R1
        STRA,R0 *PRHR           WRITE THR (THE ADDRESS 7FFC IS RHR WHEN READ)
        CPSL    RS
        RETC,UN
*
* THE 2651 REGISTER POINTERS
PRHR    ACON    H'7FFC'
PSTA    ACON    H'7FFD'
PMOD    ACON    H'7FFE'
PCMD    ACON    H'7FFF'
*
        ORG     H'02D5'

DNUM    LODA,R0 CODE            SKIP SPACES UNTIL REACH NUMBER
        BCTR,Z  LNUM            OR SPACE ENDING NUMBER
        RETC,UN
GNUM    EORZ    R0
        STRZ    R1
        STRZ    R2
        STRA,R0 CODE
LNUM    LODA,R3 BPTR
        COMA,R3 CNT             CHECK FOR E O B
        RETC,EQ
        LODA,R0 BUFF,R3,+       GET CHAR
        STRA,R3 BPTR
        COMI,R0 SPAC
        BCTR,EQ DNUM
BNUM    BSTA,UN LKUP
CNUM    LODI,R0 H'0F'           R1=AB R2=CD
        RRL,R2
        RRL,R2
        RRL,R2
        RRL,R2
        ANDZ    R2
        RRL,R1
        RRL,R1
        RRL,R1
        RRL,R1
        ANDI,R1 H'F0'
        ANDI,R2 H'F0'           R0=C R1=B0 R2=D0 R3=V
        IORZ    R1
        STRZ    R1
        LODZ    R3
        IORZ    R2
        STRZ    R2              R1=BC R2=DV
        LODI,R0 1
        STRA,R0 CODE
        BCTR,UN LNUM
*
DUMP    BSTR,UN GNUM            START ADDRESS
        BSTA,UN STRT            SUBR TO STORE R1-R2 INTO TEMP
        BSTR,UN GNUM
        ADDI,R2 1
        PPSL    WC
        ADDI,R1 0
        CPSL    WC              MAKE END ADDR NOT INCL
        STRA,R1 TEMQ
        STRA,R2 TEMQ+1
FDUM    BSTR,UN GAP
        LODI,R0 -1
        STRA,R0 CNT
        BSTA,UN CRLF            PUNCH FOR CR/LF AND START CHAR
        LODI,R0 STAR
        BSTA,UN COUT
        EORZ    R0
        STRA,R0 BCC
        LODA,R1 TEMQ            GET BYTE COUNT
        LODA,R2 TEMQ+1
        SUBA,R2 TEMP+1
        PPSL    WC
        SUBA,R1 TEMP
        CPSL    WC
        BCTA,N  EBUG            START > END ADDR
        BCTR,P  ADUM            CNT > NORMAL BLOCK SIZE
        BRNR,R2 BDUM            THIS IS SHORT BLOCK
        LODI,R3 4               EOF, PUNCH ZERO BLK
CDUM    BSTA,UN BOUT
        BDRR,R3 CDUM
        BSTR,UN GAP
        BCTA,UN MBUG
*
FORM    LODI,R3 3
        BCTR,UN AGAP
GAP     LODI,R3 50
AGAP    LODI,R0 SPAC
        BSTA,UN COUT
        BDRR,R3 AGAP
        RETC,UN
ADUM    LODI,R2 255
BDUM    STRA,R2 MCNT
        LODA,R1 TEMP            STARTING ADDRESS
        BSTA,UN BOUT
        LODA,R1 TEMP+1
        BSTA,UN BOUT
        LODA,R1 MCNT            COUNT OF DATA BYTES IN BLOCK
        BSTA,UN BOUT
        LODA,R1 BCC
        BSTA,UN BOUT
DDUM    LODA,R3 CNT
        LODA,R0 *TEMP,R3,+
        COMA,R3 MCNT
        BCTR,EQ EDUM
        STRA,R3 CNT
        STRZ    R1
        BSTA,UN BOUT
        BCTR,UN DDUM
EDUM    LODA,R1 BCC             OUTPUT BCC
        BSTA,UN BOUT
        LODA,R2 TEMP+1
        ADDA,R2 MCNT
        LODI,R1 0
        PPSL    WC
        ADDA,R1 TEMP
        CPSL    WC
        BSTA,UN STRT
        BCTA,UN FDUM
*
LOAD    BSTA,UN CHIN            LOOK FOR START CHAR
        COMI,R0 STAR
        BCFR,EQ LOAD
        EORZ    R0
        STRA,R0 BCC
        BSTA,UN BIN             READ ADDR AND COUNT IN
        STRA,R1 TEMP
        BSTA,UN BIN
        STRA,R1 TEMP+1
        BSTA,UN BIN
        BRNR,R1 ALOA            CNT=0 MEANS EOF
        BCTA,UN *TEMP
ALOA    STRA,R1 MCNT
        BSTA,UN BIN             CHECK BCC ON INFORMATION
        LODA,R0 BCC
        BCFA,Z  EBUG
        STRZ    R3              READ DATA
BLOA    STRA,R3 CNT
        BSTA,UN BIN
        LODA,R3 CNT
        COMA,R3 MCNT
        BCTR,EQ CLOA            HAVE READ BCC
        LODZ    R1
        STRA,R0 *TEMP,R3        STORE DATA
        BIRR,R3 BLOA
CLOA    LODA,R0 BCC
        BCFA,Z  EBUG
        BCTA,UN LOAD
*
        ORG     H'400'
*
COM     RES     9
XGOT    PPSL    0               MUST PRECEED THE TEMP STORAGE
        BCTR,UN *$+2
TEMP    RES     2
TEMQ    RES     2
TEMR    RES     1
TEMS    RES     1
BUFF    RES     BLEN
BPTR    RES     1
MCNT    RES     1
CNT     RES     1
CODE    RES     1
OKGO    RES     1
BCC     RES     1
MARK    RES     BMAX+1
HDAT    RES     BMAX+1
LDAT    RES     BMAX+1
HADR    RES     BMAX+1
LADR    RES     BMAX+1
        END
