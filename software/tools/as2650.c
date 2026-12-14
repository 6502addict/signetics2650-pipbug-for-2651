#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>
#include <strings.h>
#include <stdarg.h>

// as2650: Signetics 2650 cross assembler, source syntax of the Signetics "TWIN 2650
//         Assembly Language" manual (TW09005000, May 1976).
//
//   usage: as2650 [options] source.asm
//
//     -l file    listing (use - for standard output)
//     -o file    raw binary image
//     -s file    Motorola S-record file (S1 records, S9 = START address of the END statement)
//     -p file    PIPBUG load file, to be sent to the L command of PIPBUG (see below)
//     -n bytes   data bytes per record of the -p file, 1 to 255, default 16
//     -b addr    first address of the binary image (hexadecimal), default: lowest byte assembled
//     -e addr    last address of the binary image (hexadecimal), default: highest byte assembled
//     -f byte    fill byte of the binary image for the holes (hexadecimal), default 00
//     -x         extended symbols: up to 31 characters and '_' allowed (the manual says 6 characters)
//
//   Language (see the manual for the details):
//     - column 1 = '*' : comment line.  Column 1 not blank : label.  Only columns 1-72 are read.
//     - LABEL  OPERATION  OPERAND  comment      (fields separated by blanks, no blank inside an operand
//                                                 except inside a quoted constant)
//     - instructions   LODA,R0 *BUF,R3,+     BCTR,UN $+2      ZBRR 5     CPSL H'FF'
//     - directives     ORG EQU SET ACON DATA RES END EJE PRT SPC TITL PCH IF ELSE ENDIF
//     - constants      123  B'101'  O'17'  D'12'  H'1F'  H'-5'  A'x'  A'xy'  ('' is a quote)
//                      several values in DATA:  H'03,22,FC'  A'TEXT'
//     - operators      + - * /  .MOD. .SHR. .SHL.  .EQ. .NE. .GT. .LT. .GE. .LE.  .NOT. .AND. .OR. .XOR.
//                      ( )   $ = location counter   <x = low byte   >x = high byte
//
//   Error letters in the listing are those of the manual (L O R S U A P W).
//   The condition names (EQ, GT, LT, UN) and the register names (R0-R3) are not predefined,
//   the source has to define them with EQU, as the Signetics sources do.

#define MAX_LINES     20000
#define MAX_LINE_LEN  256
#define MAX_SYMBOLS   8192
#define MAX_SYMLEN    32
#define MAX_IF_DEPTH  32
#define MAX_OBJECT    512
#define ADDR_SPACE    0x10000
#define PAGE_LINES    58
#define SOURCE_COLUMNS 72

// ---------------------------------------------------------------------------------------
//  Instruction table
// ---------------------------------------------------------------------------------------

typedef enum {
  K_IMPLIED,                 // 1 byte, no operand
  K_REG1,                    // 1 byte, register (or condition) in bits 1-0
  K_IMM1,                    // 2 bytes, immediate byte only (CPSU, PPSL ...)
  K_IMMREG,                  // 2 bytes, register + immediate byte
  K_REL,                     // 2 bytes, register + hardware relative address
  K_REL_COND,                // same, but the register field is a condition (3 = unconditional)
  K_ABSIDX,                  // 3 bytes, register + 13 bit address, optional indexing
  K_ABSBR,                   // 3 bytes, register + 15 bit branch address
  K_ABSBR_COND,              // same, but the register field is a condition
  K_ZREL,                    // 2 bytes, ZBRR / ZBSR
  K_BX                       // 3 bytes, BXA / BSXA (indexed with R3)
} Kind;

typedef struct {
  const char *name;
  int         opcode;
  Kind        kind;
} Instruction;

static const Instruction instructions[] = {
  { "HALT", 0x40, K_IMPLIED }, { "NOP",  0xC0, K_IMPLIED },
  { "LPSU", 0x92, K_IMPLIED }, { "LPSL", 0x93, K_IMPLIED },
  { "SPSU", 0x12, K_IMPLIED }, { "SPSL", 0x13, K_IMPLIED },

  { "DAR",  0x94, K_REG1 }, { "RRR",  0x50, K_REG1 }, { "RRL",  0xD0, K_REG1 },
  { "WRTD", 0xF0, K_REG1 }, { "REDD", 0x70, K_REG1 }, { "WRTC", 0xB0, K_REG1 },
  { "REDC", 0x30, K_REG1 }, { "RETC", 0x14, K_REG1 }, { "RETE", 0x34, K_REG1 },
  { "LODZ", 0x00, K_REG1 }, { "EORZ", 0x20, K_REG1 }, { "ANDZ", 0x40, K_REG1 },
  { "IORZ", 0x60, K_REG1 }, { "ADDZ", 0x80, K_REG1 }, { "SUBZ", 0xA0, K_REG1 },
  { "STRZ", 0xC0, K_REG1 }, { "COMZ", 0xE0, K_REG1 },

  { "CPSU", 0x74, K_IMM1 }, { "CPSL", 0x75, K_IMM1 }, { "PPSU", 0x76, K_IMM1 },
  { "PPSL", 0x77, K_IMM1 }, { "TPSU", 0xB4, K_IMM1 }, { "TPSL", 0xB5, K_IMM1 },

  { "LODI", 0x04, K_IMMREG }, { "EORI", 0x24, K_IMMREG }, { "ANDI", 0x44, K_IMMREG },
  { "IORI", 0x64, K_IMMREG }, { "ADDI", 0x84, K_IMMREG }, { "SUBI", 0xA4, K_IMMREG },
  { "COMI", 0xE4, K_IMMREG }, { "REDE", 0x54, K_IMMREG }, { "WRTE", 0xD4, K_IMMREG },
  { "TMI",  0xF4, K_IMMREG },

  { "LODR", 0x08, K_REL }, { "EORR", 0x28, K_REL }, { "ANDR", 0x48, K_REL },
  { "IORR", 0x68, K_REL }, { "ADDR", 0x88, K_REL }, { "SUBR", 0xA8, K_REL },
  { "STRR", 0xC8, K_REL }, { "COMR", 0xE8, K_REL }, { "BRNR", 0x58, K_REL },
  { "BSNR", 0x78, K_REL }, { "BIRR", 0xD8, K_REL }, { "BDRR", 0xF8, K_REL },
  { "BCTR", 0x18, K_REL_COND }, { "BSTR", 0x38, K_REL_COND },
  { "BCFR", 0x98, K_REL_COND }, { "BSFR", 0xB8, K_REL_COND },

  { "LODA", 0x0C, K_ABSIDX }, { "EORA", 0x2C, K_ABSIDX }, { "ANDA", 0x4C, K_ABSIDX },
  { "IORA", 0x6C, K_ABSIDX }, { "ADDA", 0x8C, K_ABSIDX }, { "SUBA", 0xAC, K_ABSIDX },
  { "STRA", 0xCC, K_ABSIDX }, { "COMA", 0xEC, K_ABSIDX },

  { "BRNA", 0x5C, K_ABSBR }, { "BSNA", 0x7C, K_ABSBR }, { "BIRA", 0xDC, K_ABSBR },
  { "BDRA", 0xFC, K_ABSBR },
  { "BCTA", 0x1C, K_ABSBR_COND }, { "BSTA", 0x3C, K_ABSBR_COND },
  { "BCFA", 0x9C, K_ABSBR_COND }, { "BSFA", 0xBC, K_ABSBR_COND },

  { "ZBRR", 0x9B, K_ZREL }, { "ZBSR", 0xBB, K_ZREL },
  { "BXA",  0x9F, K_BX },   { "BSXA", 0xBF, K_BX },

  { NULL, 0, K_IMPLIED }
};

static const char *directives[] = {
  "ORG", "EQU", "SET", "ACON", "DATA", "RES", "END", "EJE", "PRT", "SPC", "TITL", "PCH",
  "IF", "ELSE", "ENDIF", NULL
};

// ---------------------------------------------------------------------------------------
//  Global state
// ---------------------------------------------------------------------------------------

typedef struct {
  char name[MAX_SYMLEN + 1];
  long value;
  int  defined;
  int  is_set;                 // defined by SET, can be redefined
  int  def_line;
} Symbol;

static Symbol symbols[MAX_SYMBOLS];
static int    symbol_count = 0;

static char  *lines[MAX_LINES + 1];          // source text, index = line number (1 based)
static char   line_error[MAX_LINES + 1];     // first error letter of each line (0 = none)
static const char *line_message[MAX_LINES + 1];
static int    line_count = 0;

static int    pass;
static int    cur_line;
static unsigned lc;                          // location counter
static unsigned line_address;                // location counter at the start of the statement
static long   start_address = 0;
static int    ended;

static int    max_symbol_length = 6;
static int    extended_symbols = 0;

static uint8_t mem[ADDR_SPACE];
static uint8_t used[ADDR_SPACE];
static int     punch_on = 1;
static int     print_on = 1;

static FILE   *listing = NULL;
static int     list_line_in_page = 0;
static int     list_page = 0;
static char    list_title[64] = "";

// Condition stack for IF / ELSE / ENDIF
static int    if_depth = 0;
static int    if_active[MAX_IF_DEPTH];       // is the current branch assembled ?
static int    if_parent[MAX_IF_DEPTH];       // was the enclosing region assembled ?
static int    skipping = 0;

// Statement bytes produced by the current line
static uint8_t object[MAX_OBJECT];
static int     object_count;

// ---------------------------------------------------------------------------------------
//  Errors
// ---------------------------------------------------------------------------------------

// Record the first error of the current line.  Used for the errors that do not depend on
// forward references, so they are the same in both passes.
static void Error(char code, const char *message) {
  if (line_error[cur_line] == 0) {
    line_error[cur_line] = code;
    line_message[cur_line] = message;
  }
}

// Same, but only in pass 2 (values of the forward references are known only then).
static void Error2(char code, const char *message) {
  if (pass == 2)
    Error(code, message);
}

// ---------------------------------------------------------------------------------------
//  Symbols
// ---------------------------------------------------------------------------------------

static Symbol *FindSymbol(const char *name) {
  int i;

  for (i = 0; i < symbol_count; i++) {
    if (strcmp(symbols[i].name, name) == 0)
      return &symbols[i];
  }
  return NULL;
}

static int IsSymbolStart(int c) {
  return isalpha(c);
}

static int IsSymbolChar(int c) {
  return isalnum(c) || ((c != 0) && (strchr("#@?!\"%", c) != NULL)) || (extended_symbols && (c == '_'));
}

static int IsReserved(const char *name) {
  int i;

  for (i = 0; instructions[i].name != NULL; i++) {
    if (strcasecmp(name, instructions[i].name) == 0)
      return 1;
  }
  for (i = 0; directives[i] != NULL; i++) {
    if (strcasecmp(name, directives[i]) == 0)
      return 1;
  }
  return (strcasecmp(name, "ON") == 0) || (strcasecmp(name, "OFF") == 0);
}

static int ValidSymbol(const char *name) {
  const char *p;

  if (!IsSymbolStart((unsigned char) name[0]))
    return 0;
  if ((int) strlen(name) > max_symbol_length)
    return 0;
  for (p = name; *p != 0; p++) {
    if (!IsSymbolChar((unsigned char) *p))
      return 0;
  }
  return !IsReserved(name);
}

// Define a label, an EQU or a SET symbol.
static void DefineSymbol(const char *name, long value, int is_set) {
  Symbol *s;

  if (!ValidSymbol(name)) {
    Error('L', "invalid label");
    return;
  }
  s = FindSymbol(name);
  if (s == NULL) {
    if (symbol_count >= MAX_SYMBOLS) {
      Error('L', "symbol table full");
      return;
    }
    s = &symbols[symbol_count++];
    memset(s, 0, sizeof(*s));
    strcpy(s->name, name);
  } else if (s->defined) {
    if (is_set && s->is_set) {
      // redefinition by SET is allowed
    } else if ((pass == 2) && (s->def_line == cur_line)) {
      // pass 2 meets again the definition of pass 1
    } else {
      Error('L', "symbol already defined");
      return;
    }
  }
  s->value = value;
  s->defined = 1;
  s->is_set = is_set;
  s->def_line = cur_line;
}

// ---------------------------------------------------------------------------------------
//  Constants and expressions
// ---------------------------------------------------------------------------------------

#define MAX_VALUES 128

static const char *ep;                  // expression cursor
static int         strict;              // forward references are errors in this expression

static int DigitValue(int c) {
  if ((c >= '0') && (c <= '9'))
    return c - '0';
  c = toupper(c);
  if ((c >= 'A') && (c <= 'F'))
    return c - 'A' + 10;
  return 99;
}

static int IsConstantStart(const char *p) {
  return (p[0] != 0) && (strchr("ABODHabodh", p[0]) != NULL) && (p[1] == '\'');
}

// Parse X'....' at *pp (X = A B O D H).  The values go to vals[], the cursor moves after the
// closing quote.  Returns the number of values, or -1 on a syntax error.
static int ParseConstant(const char **pp, long *vals, int *is_char) {
  const char *p = *pp;
  int radix = 0;
  int count = 0;
  int type = toupper((unsigned char) p[0]);

  p += 2;
  *is_char = (type == 'A');
  if (type == 'A') {
    for (;;) {
      if (*p == 0)
        return -1;
      if (*p == '\'') {
        if (p[1] == '\'') {
          p++;
        } else {
          p++;
          break;
        }
      }
      if (count >= MAX_VALUES)
        return -1;
      vals[count++] = (unsigned char) *p & 0x7F;
      p++;
    }
    *pp = p;
    return count;
  }
  radix = (type == 'B') ? 2 : (type == 'O') ? 8 : (type == 'D') ? 10 : 16;
  for (;;) {
    long v = 0;
    int negative = 0;
    int digits = 0;

    if (*p == '-') {
      negative = 1;
      p++;
    } else if (*p == '+') {
      p++;
    }
    while ((*p != 0) && (*p != ',') && (*p != '\'')) {
      int d = DigitValue((unsigned char) *p);

      if (d >= radix)
        return -1;
      v = v * radix + d;
      if (v > 0x7FFFFFFL)
        return -1;
      digits++;
      p++;
    }
    if (digits == 0)
      return -1;
    if (count >= MAX_VALUES)
      return -1;
    vals[count++] = negative ? -v : v;
    if (*p == ',') {
      p++;
      continue;
    }
    if (*p == '\'') {
      p++;
      break;
    }
    return -1;
  }
  *pp = p;
  return count;
}

static long ExprOr(void);

static int MatchOperator(const char *name) {
  size_t n = strlen(name);

  if (strncasecmp(ep, name, n) == 0) {
    ep += n;
    return 1;
  }
  return 0;
}

static long Primary(void) {
  long v = 0;

  if (*ep == '(') {
    ep++;
    v = ExprOr();
    if (*ep != ')') {
      Error('S', "missing )");
    } else {
      ep++;
    }
    return v;
  }
  if (*ep == '$') {
    ep++;
    return line_address;
  }
  if (isdigit((unsigned char) *ep)) {
    while (isdigit((unsigned char) *ep)) {
      v = v * 10 + (*ep - '0');
      if (v > 0x7FFFFFFL) {
        Error('A', "number too large");
        v = 0;
      }
      ep++;
    }
    return v;
  }
  if (IsConstantStart(ep)) {
    long vals[MAX_VALUES];
    int is_char;
    int n = ParseConstant(&ep, vals, &is_char);

    if (n < 0) {
      Error('S', "bad constant");
      while ((*ep != 0) && (*ep != ','))
        ep++;
      return 0;
    }
    if (is_char) {
      if (n == 1)
        return vals[0];
      if (n == 2)
        return vals[0] * 256 + vals[1];
      Error('A', "string of 1 or 2 characters expected");
      return 0;
    }
    if (n != 1)
      Error('S', "single constant expected");
    return vals[0];
  }
  if (IsSymbolStart((unsigned char) *ep)) {
    char name[MAX_SYMLEN + 1];
    int n = 0;
    Symbol *s;

    while (IsSymbolChar((unsigned char) *ep)) {
      if (n < MAX_SYMLEN)
        name[n++] = *ep;
      ep++;
    }
    name[n] = 0;
    s = FindSymbol(name);
    if ((s == NULL) || !s->defined) {
      if (strict)
        Error('U', "undefined symbol");
      else
        Error2('U', "undefined symbol");
      return 0;
    }
    if (strict && (s->def_line >= cur_line) && !s->is_set) {
      Error('U', "forward reference not allowed here");
      return 0;
    }
    return s->value;
  }
  Error('S', "syntax error in expression");
  if (*ep != 0)
    ep++;
  return 0;
}

static long Term(void) {
  long v = Primary();

  for (;;) {
    long r;

    if (*ep == '*') {
      ep++;
      v = v * Primary();
    } else if (*ep == '/') {
      ep++;
      r = Primary();
      if (r == 0) {
        Error2('A', "division by zero");
      } else {
        v = v / r;
      }
    } else if (strncasecmp(ep, ".MOD.", 5) == 0) {
      ep += 5;
      r = Primary();
      if (r == 0) {
        Error2('A', "division by zero");
      } else {
        v = v % r;
      }
    } else if (strncasecmp(ep, ".SHR.", 5) == 0) {
      ep += 5;
      r = Primary();
      v = (r >= 32) ? 0 : (long) ((unsigned long) (v & 0xFFFF) >> r);
    } else if (strncasecmp(ep, ".SHL.", 5) == 0) {
      ep += 5;
      r = Primary();
      v = (r >= 32) ? 0 : (long) ((unsigned long) v << r);
    } else {
      return v;
    }
  }
}

static long Arith(void) {
  long v = 0;

  if (*ep == '-') {
    ep++;
    v = -Term();
  } else if (*ep == '+') {
    ep++;
    v = Term();
  } else {
    v = Term();
  }
  for (;;) {
    if (*ep == '+') {
      ep++;
      v += Term();
    } else if (*ep == '-') {
      ep++;
      v -= Term();
    } else {
      return v;
    }
  }
}

static long Relational(void) {
  long v = Arith();

  for (;;) {
    long r;

    if (MatchOperator(".EQ.")) {
      r = Arith();
      v = (v == r);
    } else if (MatchOperator(".NE.")) {
      r = Arith();
      v = (v != r);
    } else if (MatchOperator(".GT.")) {
      r = Arith();
      v = (v > r);
    } else if (MatchOperator(".LT.")) {
      r = Arith();
      v = (v < r);
    } else if (MatchOperator(".GE.")) {
      r = Arith();
      v = (v >= r);
    } else if (MatchOperator(".LE.")) {
      r = Arith();
      v = (v <= r);
    } else {
      return v;
    }
  }
}

static long ExprNot(void) {
  if (MatchOperator(".NOT."))
    return !ExprNot();
  return Relational();
}

static long ExprAnd(void) {
  long v = ExprNot();

  while (MatchOperator(".AND."))
    v = v & ExprNot();
  return v;
}

static long ExprOr(void) {
  long v = ExprAnd();

  for (;;) {
    if (MatchOperator(".OR."))
      v = v | ExprAnd();
    else if (MatchOperator(".XOR."))
      v = v ^ ExprAnd();
    else
      return v;
  }
}

// Evaluate a whole expression string.  '<' takes the low byte, '>' the high byte.
static long Evaluate(const char *text, int must_be_defined) {
  long v;
  int low = 0;
  int high = 0;

  ep = text;
  strict = must_be_defined;
  if (*ep == '<') {
    low = 1;
    ep++;
  } else if (*ep == '>') {
    high = 1;
    ep++;
  }
  v = ExprOr();
  if (*ep != 0)
    Error('S', "unexpected characters after the expression");
  if (low)
    v = v & 0xFF;
  if (high)
    v = (v >> 8) & 0xFF;
  return v;
}

// ---------------------------------------------------------------------------------------
//  Listing
// ---------------------------------------------------------------------------------------

static void ListHeader(void) {
  list_page++;
  fprintf(listing, "\nAS2650 SIGNETICS 2650 ASSEMBLER   %-38s PAGE %04d\n\n", list_title, list_page);
  fprintf(listing, "LINE ADDR OBJECT E SOURCE\n");
  list_line_in_page = 3;
}

static void ListNewPage(void) {
  if (listing != NULL)
    ListHeader();
}

static void ListCheckPage(void) {
  if ((list_page == 0) || (list_line_in_page >= PAGE_LINES))
    ListHeader();
}

static void ExpandTabs(const char *src, char *dst, size_t size) {
  size_t col = 0;

  while ((*src != 0) && (col + 1 < size)) {
    if (*src == '\t') {
      do {
        dst[col++] = ' ';
      } while ((col % 8 != 0) && (col + 1 < size));
    } else {
      dst[col++] = *src;
    }
    src++;
  }
  dst[col] = 0;
}

// One listing line.  address < 0 : no address column; nbytes : object bytes shown on this line.
static void ListLine(long address, const uint8_t *bytes, int nbytes, const char *source) {
  char objtext[16];
  char text[MAX_LINE_LEN * 2];
  int i;

  if ((listing == NULL) || !print_on || (pass != 2))
    return;
  ListCheckPage();
  objtext[0] = 0;
  for (i = 0; i < nbytes; i++)
    sprintf(objtext + strlen(objtext), "%02X", bytes[i]);
  ExpandTabs(source, text, sizeof(text));
  if (address >= 0)
    fprintf(listing, "%04d %04lX %-6s %c %s\n", cur_line, address & 0xFFFF, objtext,
            line_error[cur_line] ? line_error[cur_line] : ' ', text);
  else
    fprintf(listing, "%04d      %-6s %c %s\n", cur_line, objtext,
            line_error[cur_line] ? line_error[cur_line] : ' ', text);
  list_line_in_page++;
}

// Statement listing: the first 3 bytes with the source, the others on continuation lines.
static void ListStatement(long address, const char *source) {
  int done;

  if (object_count == 0) {
    ListLine(address, object, 0, source);
    return;
  }
  done = (object_count > 3) ? 3 : object_count;
  ListLine(address, object, done, source);
  while (done < object_count) {
    int n = object_count - done;
    char saved = line_error[cur_line];

    if (n > 3)
      n = 3;
    line_error[cur_line] = 0;
    if (listing != NULL && print_on && (pass == 2)) {
      char objtext[16];
      int i;

      ListCheckPage();
      objtext[0] = 0;
      for (i = 0; i < n; i++)
        sprintf(objtext + strlen(objtext), "%02X", object[done + i]);
      fprintf(listing, "     %04X %-6s\n", (unsigned) (address + done) & 0xFFFF, objtext);
      list_line_in_page++;
    }
    line_error[cur_line] = saved;
    done += n;
  }
}

// ---------------------------------------------------------------------------------------
//  Object bytes
// ---------------------------------------------------------------------------------------

static void PutByte(int value) {
  if (object_count >= MAX_OBJECT) {
    Error('A', "too many bytes in one statement");
    return;
  }
  object[object_count++] = (uint8_t) value;
}

// Store the bytes of the statement at the location counter.
static void Commit(void) {
  int i;

  if (lc + object_count > ADDR_SPACE) {
    Error('A', "location counter beyond 64K");
    return;
  }
  for (i = 0; i < object_count; i++) {
    unsigned a = lc + i;

    if ((pass == 2) && punch_on) {
      if (used[a] && (mem[a] != object[i]))
        Error('W', "overwrites bytes already assembled");
      mem[a] = object[i];
      used[a] = 1;
    }
  }
  lc += object_count;
}

// ---------------------------------------------------------------------------------------
//  Statement parsing helpers
// ---------------------------------------------------------------------------------------

#define MAX_PARTS 8

// Split an operand at the commas that are not inside quotes or parentheses.
static int SplitOperand(char *operand, char *parts[]) {
  int count = 0;
  int quoted = 0;
  int depth = 0;
  char *p = operand;

  parts[count++] = p;
  for (; *p != 0; p++) {
    if (*p == '\'') {
      quoted = !quoted;
    } else if (!quoted && (*p == '(')) {
      depth++;
    } else if (!quoted && (*p == ')')) {
      depth--;
    } else if (!quoted && (depth == 0) && (*p == ',')) {
      *p = 0;
      if (count < MAX_PARTS)
        parts[count++] = p + 1;
      else
        Error('S', "too many operand fields");
    }
  }
  return count;
}

// Register or condition field: 0..3
static int EvaluateRegister(const char *text) {
  long v;

  if ((text == NULL) || (text[0] == 0)) {
    Error('R', "register field missing");
    return 0;
  }
  v = Evaluate(text, 0);
  if (pass == 2 || v != 0) {
    if ((v < 0) || (v > 3)) {
      Error2('R', "register must be 0-3");
      return 0;
    }
  }
  return (int) v;
}

static long EvaluateAddress(const char *text) {
  long v = Evaluate(text, 0);

  if ((v < 0) || (v > 0x7FFF))
    Error2('A', "address out of range 0-7FFF");
  return v & 0x7FFF;
}

static int ByteValue(const char *text) {
  long v = Evaluate(text, 0);

  if ((v < -256) || (v > 255))
    Error2('W', "value does not fit in a byte, low byte used");
  return (int) (v & 0xFF);
}

// Hardware relative displacement (7 bits) from the instruction at "address" of "size" bytes.
static int RelativeDisplacement(long target, unsigned address, int size) {
  long d;

  if (pass == 1)
    return 0;
  if (((target >> 13) & 3) != ((address >> 13) & 3))
    Error('P', "target is not in the page of the instruction");
  d = (target - (long) (address + size)) & 0x1FFF;
  if (d >= 0x1000)
    d -= 0x2000;
  if ((d < -64) || (d > 63)) {
    Error('A', "relative displacement out of range -64..+63");
    return 0;
  }
  return (int) (d & 0x7F);
}

// ---------------------------------------------------------------------------------------
//  Instructions
// ---------------------------------------------------------------------------------------

static void AssembleInstruction(const Instruction *ins, char *regfield, char *operand) {
  char *parts[MAX_PARTS];
  int nparts = 0;
  int reg = 0;
  int indirect = 0;
  long target;
  char *addr;

  if (operand[0] != 0)
    nparts = SplitOperand(operand, parts);

  switch (ins->kind) {
    case K_IMPLIED:
      // no operand: what follows is a comment
      PutByte(ins->opcode);
      break;

    case K_REG1:
      // register comes with the comma (DAR,R1, what follows is a comment) or as the operand (LODZ R1)
      if (regfield[0] != 0)
        nparts = 0;
      if (nparts > 1) {
        Error('S', "syntax error");
      }
      reg = EvaluateRegister((regfield[0] != 0) ? regfield : (nparts ? parts[0] : NULL));
      if (((ins->opcode == 0x00) || (ins->opcode == 0x40) || (ins->opcode == 0xC0)) && (reg == 0))
        Error('W', "unusual form: opcode of register zero form is HALT/NOP/undefined");
      PutByte(ins->opcode | reg);
      break;

    case K_IMM1:
      if ((regfield[0] != 0) || (nparts != 1))
        Error('S', "one immediate operand expected");
      PutByte(ins->opcode);
      PutByte((nparts > 0) ? ByteValue(parts[0]) : 0);
      break;

    case K_IMMREG:
      reg = EvaluateRegister(regfield);
      if (nparts != 1)
        Error('S', "one immediate operand expected");
      PutByte(ins->opcode | reg);
      PutByte((nparts > 0) ? ByteValue(parts[0]) : 0);
      break;

    case K_REL:
    case K_REL_COND:
      reg = EvaluateRegister(regfield);
      if ((ins->kind == K_REL_COND) && (reg == 3) && (ins->opcode >= 0x98))
        Error('R', "no unconditional form of branch on condition false");
      if (nparts != 1) {
        Error('S', "one address operand expected");
        PutByte(ins->opcode | reg);
        PutByte(0);
        break;
      }
      addr = parts[0];
      if (addr[0] == '*') {
        indirect = 1;
        addr++;
      }
      target = EvaluateAddress(addr);
      PutByte(ins->opcode | reg);
      PutByte((indirect ? 0x80 : 0) | RelativeDisplacement(target, line_address, 2));
      break;

    case K_ABSBR:
    case K_ABSBR_COND:
      reg = EvaluateRegister(regfield);
      if ((ins->kind == K_ABSBR_COND) && (reg == 3) && (ins->opcode >= 0x98))
        Error('R', "no unconditional form of branch on condition false");
      if (nparts != 1) {
        Error('S', "one address operand expected");
        PutByte(ins->opcode | reg);
        PutByte(0);
        PutByte(0);
        break;
      }
      addr = parts[0];
      if (addr[0] == '*') {
        indirect = 1;
        addr++;
      }
      target = EvaluateAddress(addr);
      PutByte(ins->opcode | reg);
      PutByte((indirect ? 0x80 : 0) | (int) ((target >> 8) & 0x7F));
      PutByte((int) (target & 0xFF));
      break;

    case K_ABSIDX: {
      int index_mode = 0;               // 0 none, 1 auto increment, 2 auto decrement, 3 indexed
      int index_reg;
      int dest = EvaluateRegister(regfield);

      if ((nparts < 1) || (nparts > 3)) {
        Error('S', "address operand expected");
        PutByte(ins->opcode | dest);
        PutByte(0);
        PutByte(0);
        break;
      }
      addr = parts[0];
      if (addr[0] == '*') {
        indirect = 1;
        addr++;
      }
      target = EvaluateAddress(addr);
      reg = dest;
      if (nparts >= 2) {
        index_reg = EvaluateRegister(parts[1]);
        index_mode = 3;
        if (nparts == 3) {
          if (strcmp(parts[2], "+") == 0)
            index_mode = 1;
          else if (strcmp(parts[2], "-") == 0)
            index_mode = 2;
          else
            Error('S', "+ or - expected after the index register");
        }
        if (dest != 0)
          Error('R', "an indexed instruction must use R0 as destination");
        reg = index_reg;
      }
      if ((pass == 2) && (((target >> 13) & 3) != ((line_address >> 13) & 3)))
        Error('P', "target is not in the page of the instruction");
      PutByte(ins->opcode | reg);
      PutByte((indirect ? 0x80 : 0) | (index_mode << 5) | (int) ((target >> 8) & 0x1F));
      PutByte((int) (target & 0xFF));
      break;
    }

    case K_ZREL:
      if ((regfield[0] != 0) || (nparts != 1)) {
        Error('S', "one address operand expected");
        PutByte(ins->opcode);
        PutByte(0);
        break;
      }
      addr = parts[0];
      if (addr[0] == '*') {
        indirect = 1;
        addr++;
      }
      target = EvaluateAddress(addr);
      PutByte(ins->opcode);
      if (pass == 2) {
        // relative to byte 0 of page 0, so the target is 0..63 or 1FC0..1FFF
        if (target < 64) {
          PutByte((indirect ? 0x80 : 0) | (int) target);
        } else if ((target >= 0x1FC0) && (target <= 0x1FFF)) {
          PutByte((indirect ? 0x80 : 0) | (int) (target & 0x7F));
        } else {
          Error('A', "ZBRR/ZBSR target must be in 0..63 or 1FC0..1FFF");
          PutByte(0);
        }
      } else {
        PutByte(0);
      }
      break;

    case K_BX:
      if ((regfield[0] != 0) || (nparts < 1) || (nparts > 2)) {
        Error('S', "address operand expected");
        PutByte(ins->opcode);
        PutByte(0);
        PutByte(0);
        break;
      }
      addr = parts[0];
      if (addr[0] == '*') {
        indirect = 1;
        addr++;
      }
      target = EvaluateAddress(addr);
      if (nparts == 2) {
        if (EvaluateRegister(parts[1]) != 3)
          Error('R', "BXA and BSXA index with register 3 only");
      }
      PutByte(ins->opcode);
      PutByte((indirect ? 0x80 : 0) | (int) ((target >> 8) & 0x7F));
      PutByte((int) (target & 0xFF));
      break;
  }
}

// ---------------------------------------------------------------------------------------
//  Directives
// ---------------------------------------------------------------------------------------

// DATA: constants (A'text', H'01,02,03' ...) or expressions, one byte each.
static void AssembleData(char *operand) {
  char *parts[MAX_PARTS * 16];
  char *p = operand;
  int quoted = 0;
  int depth = 0;
  int count = 0;

  // split by hand, this list can be long
  parts[count++] = p;
  for (; *p != 0; p++) {
    if (*p == '\'') {
      quoted = !quoted;
    } else if (!quoted && (*p == '(')) {
      depth++;
    } else if (!quoted && (*p == ')')) {
      depth--;
    } else if (!quoted && (depth == 0) && (*p == ',')) {
      *p = 0;
      if (count < MAX_PARTS * 16)
        parts[count++] = p + 1;
    }
  }
  if (operand[0] == 0) {
    Error('S', "operand expected");
    return;
  }
  for (int i = 0; i < count; i++) {
    const char *q = parts[i];
    long vals[MAX_VALUES];
    int is_char;

    if (IsConstantStart(q)) {
      int n = ParseConstant(&q, vals, &is_char);

      if ((n > 0) && (*q == 0)) {
        for (int j = 0; j < n; j++)
          PutByte((int) (vals[j] & 0xFF));
        continue;
      }
    }
    PutByte(ByteValue(parts[i]));
  }
}

static void AssembleAcon(char *operand) {
  char *parts[MAX_PARTS * 16];
  int count = 0;
  char *p = operand;
  int quoted = 0;
  int depth = 0;

  if (operand[0] == 0) {
    Error('S', "operand expected");
    return;
  }
  parts[count++] = p;
  for (; *p != 0; p++) {
    if (*p == '\'') {
      quoted = !quoted;
    } else if (!quoted && (*p == '(')) {
      depth++;
    } else if (!quoted && (*p == ')')) {
      depth--;
    } else if (!quoted && (depth == 0) && (*p == ',')) {
      *p = 0;
      if (count < MAX_PARTS * 16)
        parts[count++] = p + 1;
    }
  }
  for (int i = 0; i < count; i++) {
    long v = Evaluate(parts[i], 0);

    PutByte((int) ((v >> 8) & 0xFF));
    PutByte((int) (v & 0xFF));
  }
}

static int OnOff(const char *operand) {
  if (strcasecmp(operand, "ON") == 0)
    return 1;
  if (strcasecmp(operand, "OFF") == 0)
    return 0;
  Error('S', "ON or OFF expected");
  return -1;
}

// ---------------------------------------------------------------------------------------
//  Line processing
// ---------------------------------------------------------------------------------------

static void SkipBlanks(char **p) {
  while ((**p == ' ') || (**p == '\t'))
    (*p)++;
}

static void ProcessLine(int number) {
  char buf[MAX_LINE_LEN];
  char label[MAX_SYMLEN + 64];
  char opfield[64];
  char mnemonic[64];
  char *regfield;
  char operand[MAX_LINE_LEN];
  char *p;
  int n;
  const Instruction *ins = NULL;
  int directive = -1;
  int i;
  int quoted;
  long v;

  cur_line = number;
  object_count = 0;
  label[0] = 0;
  strncpy(buf, lines[number], sizeof(buf) - 1);
  buf[sizeof(buf) - 1] = 0;
  if (strlen(buf) > SOURCE_COLUMNS)
    buf[SOURCE_COLUMNS] = 0;
  line_address = lc;

  if (buf[0] == '*') {
    if (!skipping)
      ListLine(-1, object, 0, lines[number]);
    return;
  }

  p = buf;
  if ((*p != ' ') && (*p != '\t') && (*p != 0)) {
    n = 0;
    while ((*p != 0) && (*p != ' ') && (*p != '\t')) {
      if (n < (int) sizeof(label) - 1)
        label[n++] = *p;
      p++;
    }
    label[n] = 0;
  }
  SkipBlanks(&p);
  if (*p == 0) {
    // blank line or label alone
    if (!skipping) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      ListLine((label[0] != 0) ? (long) lc : -1, object, 0, lines[number]);
    }
    return;
  }

  // operation field, may contain the register: LODA,R0
  n = 0;
  while ((*p != 0) && (*p != ' ') && (*p != '\t')) {
    if (n < (int) sizeof(opfield) - 1)
      opfield[n++] = *p;
    p++;
  }
  opfield[n] = 0;
  regfield = strchr(opfield, ',');
  if (regfield != NULL) {
    *regfield++ = 0;
  } else {
    regfield = opfield + strlen(opfield);
  }
  for (i = 0; opfield[i] != 0; i++)
    mnemonic[i] = (char) toupper((unsigned char) opfield[i]);
  mnemonic[i] = 0;

  // operand field: up to the first blank outside of quotes (TITL takes the whole rest)
  SkipBlanks(&p);
  n = 0;
  quoted = 0;
  if (strcmp(mnemonic, "TITL") == 0) {
    while ((*p != 0) && (n < (int) sizeof(operand) - 1))
      operand[n++] = *p++;
  } else {
    while ((*p != 0) && (quoted || ((*p != ' ') && (*p != '\t')))) {
      if (*p == '\'')
        quoted = !quoted;
      if (n < (int) sizeof(operand) - 1)
        operand[n++] = *p;
      p++;
    }
  }
  operand[n] = 0;

  for (i = 0; directives[i] != NULL; i++) {
    if (strcmp(mnemonic, directives[i]) == 0)
      directive = i;
  }

  // conditional assembly is handled even when the lines are skipped
  if (directive >= 0) {
    const char *d = directives[directive];

    if (strcmp(d, "IF") == 0) {
      if (if_depth >= MAX_IF_DEPTH) {
        Error('S', "IF nested too deep");
        return;
      }
      if_parent[if_depth] = !skipping;
      if (!skipping) {
        if (label[0] != 0)
          DefineSymbol(label, lc, 0);
        v = Evaluate(operand, 1);
        if_active[if_depth] = (v != 0);
        skipping = (v == 0);
      } else {
        if_active[if_depth] = 0;
      }
      if_depth++;
      return;
    }
    if (strcmp(d, "ELSE") == 0) {
      if (if_depth == 0) {
        Error('S', "ELSE without IF");
        return;
      }
      if (if_parent[if_depth - 1]) {
        if_active[if_depth - 1] = !if_active[if_depth - 1];
        skipping = !if_active[if_depth - 1];
      }
      return;
    }
    if (strcmp(d, "ENDIF") == 0) {
      if (if_depth == 0) {
        Error('S', "ENDIF without IF");
        return;
      }
      if_depth--;
      skipping = !if_parent[if_depth];
      return;
    }
  }
  if (skipping)
    return;

  if (directive < 0) {
    for (i = 0; instructions[i].name != NULL; i++) {
      if (strcmp(mnemonic, instructions[i].name) == 0)
        ins = &instructions[i];
    }
    if (ins == NULL) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      Error('O', "unknown operation code");
      ListLine(lc, object, 0, lines[number]);
      return;
    }
    if (label[0] != 0)
      DefineSymbol(label, lc, 0);
    AssembleInstruction(ins, regfield, operand);
    Commit();
    ListStatement(line_address, lines[number]);
    return;
  }

  // directives
  {
    const char *d = directives[directive];
    long shown = -1;                        // value shown in the address column

    if (regfield[0] != 0)
      Error('S', "directives take no register field");

    if (strcmp(d, "ORG") == 0) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      v = Evaluate(operand, 1);
      if ((v < 0) || (v >= ADDR_SPACE)) {
        Error('A', "ORG address out of range");
      } else {
        lc = (unsigned) v;
      }
      shown = lc;
    } else if ((strcmp(d, "EQU") == 0) || (strcmp(d, "SET") == 0)) {
      if (label[0] == 0) {
        Error('L', "EQU or SET needs a label");
        v = 0;
      } else {
        v = Evaluate(operand, 1);
        DefineSymbol(label, v, strcmp(d, "SET") == 0);
      }
      shown = v & 0xFFFF;
    } else if (strcmp(d, "RES") == 0) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      v = Evaluate(operand, 1);
      if ((v < 0) || (lc + v > ADDR_SPACE)) {
        Error('A', "RES size out of range");
      } else {
        lc += (unsigned) v;
      }
      shown = line_address;
    } else if (strcmp(d, "DATA") == 0) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      AssembleData(operand);
      Commit();
      ListStatement(line_address, lines[number]);
      return;
    } else if (strcmp(d, "ACON") == 0) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      AssembleAcon(operand);
      Commit();
      ListStatement(line_address, lines[number]);
      return;
    } else if (strcmp(d, "END") == 0) {
      if (label[0] != 0)
        DefineSymbol(label, lc, 0);
      start_address = (operand[0] != 0) ? Evaluate(operand, 0) : 0;
      ListLine(-1, object, 0, lines[number]);
      ended = 1;
      return;
    } else if (strcmp(d, "EJE") == 0) {
      if (pass == 2)
        ListNewPage();
      return;
    } else if (strcmp(d, "SPC") == 0) {
      v = Evaluate(operand, 1);
      if ((pass == 2) && (listing != NULL) && print_on) {
        if ((v < 0) || (list_line_in_page + v >= PAGE_LINES)) {
          ListNewPage();
        } else {
          for (i = 0; i < v; i++)
            fprintf(listing, "\n");
          list_line_in_page += (int) v;
        }
      }
      return;
    } else if (strcmp(d, "TITL") == 0) {
      size_t len = strlen(operand);

      while ((len > 0) && (operand[len - 1] == ' '))
        operand[--len] = 0;
      if (len > 38)
        operand[38] = 0;
      snprintf(list_title, sizeof(list_title), "%s", operand);
      if (pass == 2)
        ListNewPage();
      return;
    } else if (strcmp(d, "PRT") == 0) {
      int r = OnOff(operand);

      if (r >= 0)
        print_on = r;
      return;
    } else if (strcmp(d, "PCH") == 0) {
      int r = OnOff(operand);

      if (r >= 0)
        punch_on = r;
      return;
    }
    ListLine(shown, object, 0, lines[number]);
  }
}

// ---------------------------------------------------------------------------------------
//  Passes and outputs
// ---------------------------------------------------------------------------------------

static void RunPass(int number) {
  int i;

  pass = number;
  lc = 0;
  ended = 0;
  skipping = 0;
  if_depth = 0;
  punch_on = 1;
  print_on = 1;
  list_title[0] = 0;
  if (pass == 2) {
    // a SET symbol takes its value at the point of the source where it is used
    for (i = 0; i < symbol_count; i++) {
      if (symbols[i].is_set)
        symbols[i].defined = 0;
    }
    if (listing != NULL)
      ListHeader();
  }
  for (i = 1; (i <= line_count) && !ended; i++)
    ProcessLine(i);
  if (if_depth != 0) {
    cur_line = line_count;
    Error('S', "IF without ENDIF");
  }
}

static int CompareSymbols(const void *a, const void *b) {
  return strcmp(((const Symbol *) a)->name, ((const Symbol *) b)->name);
}

static void PrintSymbolTable(void) {
  int i;
  int column = 0;
  Symbol *sorted;

  if (listing == NULL)
    return;
  sorted = malloc(sizeof(Symbol) * (symbol_count + 1));
  memcpy(sorted, symbols, sizeof(Symbol) * symbol_count);
  qsort(sorted, symbol_count, sizeof(Symbol), CompareSymbols);
  fprintf(listing, "\nSYMBOL TABLE\n\n");
  for (i = 0; i < symbol_count; i++) {
    fprintf(listing, "%-*s %04lX%s", extended_symbols ? MAX_SYMLEN : 6, sorted[i].name,
            sorted[i].value & 0xFFFF, (++column % 4 == 0) ? "\n" : "    ");
  }
  if (column % 4 != 0)
    fprintf(listing, "\n");
  free(sorted);
}

static int ParseHex(const char *s, long *value) {
  char *end;

  *value = strtol(s, &end, 16);
  return (*end == 0) && (end != s);
}

static void WriteBinary(const char *name, long first, long last, int fill) {
  FILE *f;
  long a;

  if (first < 0) {
    for (a = 0; (a < ADDR_SPACE) && !used[a]; a++)
      ;
    if (a == ADDR_SPACE) {
      fprintf(stderr, "as2650: nothing was assembled, no binary written\n");
      return;
    }
    first = a;
  }
  if (last < 0) {
    for (a = ADDR_SPACE - 1; (a >= 0) && !used[a]; a--)
      ;
    last = a;
  }
  f = fopen(name, "wb");
  if (f == NULL) {
    perror(name);
    return;
  }
  for (a = first; a <= last; a++)
    fputc(used[a] ? mem[a] : fill, f);
  fclose(f);
}

static void WriteS19(const char *name) {
  FILE *f = fopen(name, "w");
  long a = 0;

  if (f == NULL) {
    perror(name);
    return;
  }
  fprintf(f, "S0030000FC\n");
  while (a < ADDR_SPACE) {
    int n = 0;
    int sum;
    long b;

    if (!used[a]) {
      a++;
      continue;
    }
    while ((a + n < ADDR_SPACE) && used[a + n] && (n < 16) && (((a + n) & 0xFFFF) == a + n))
      n++;
    sum = n + 3 + (int) (a >> 8) + (int) (a & 0xFF);
    fprintf(f, "S1%02X%04lX", n + 3, a & 0xFFFF);
    for (b = a; b < a + n; b++) {
      fprintf(f, "%02X", mem[b]);
      sum += mem[b];
    }
    fprintf(f, "%02X\n", (~sum) & 0xFF);
    a += n;
  }
  {
    int sum = 3 + (int) ((start_address >> 8) & 0xFF) + (int) (start_address & 0xFF);

    fprintf(f, "S903%04lX%02X\n", start_address & 0xFFFF, (~sum) & 0xFF);
  }
  fclose(f);
}

// PIPBUG load format, the one of the L command (and of the D command):
//
//   :AAAANNBB dd dd dd ... BB        all the bytes are two hexadecimal digits, uppercase
//
//   AAAA  address of the first data byte        NN  number of data bytes (1 to 255)
//   BB    check byte, see below                 dd  the data bytes
//
// The check byte is computed by PIPBUG as : BCC = rotate_left(BCC xor byte), starting from 0
// after the ':'.  It is sent twice : after AAAANN (the header), then after the data.  Each
// time its value is the BCC of the bytes before it, so that the BCC of the loader is 0 after it.
// A record with NN = 00 ends the load : PIPBUG jumps to AAAA (the address of the END statement
// here, 0000 when the END has no operand, which restarts PIPBUG).
// Between the records PIPBUG ignores everything that is not a ':', so a record can be on a line
// of its own.
static int pipbug_bcc;

static void PipbugByte(FILE *f, int value) {
  int x = (pipbug_bcc ^ value) & 0xFF;

  fprintf(f, "%02X", value & 0xFF);
  pipbug_bcc = ((x << 1) | (x >> 7)) & 0xFF;
}

static void WritePipbug(const char *name, int records_size) {
  FILE *f = fopen(name, "w");
  long a = 0;

  if (f == NULL) {
    perror(name);
    return;
  }
  while (a < 0x10000) {
    int n = 0;
    long b;

    if (!used[a]) {
      a++;
      continue;
    }
    while ((a + n < 0x10000) && used[a + n] && (n < records_size))
      n++;
    pipbug_bcc = 0;
    fputc(':', f);
    PipbugByte(f, (int) (a >> 8));
    PipbugByte(f, (int) (a & 0xFF));
    PipbugByte(f, n);
    PipbugByte(f, pipbug_bcc);              // the check byte of the header
    for (b = a; b < a + n; b++)
      PipbugByte(f, mem[b]);
    PipbugByte(f, pipbug_bcc);              // the check byte of the data
    fputs("\r\n", f);
    a += n;
  }
  fprintf(f, ":%04lX00\r\n", start_address & 0xFFFF);
  fclose(f);
}

static void Usage(void) {
  fprintf(stderr,
          "usage: as2650 [-l listing] [-o binary] [-s srecord] [-p pipbug] [-n bytes] [-b first] [-e last] [-f fill] [-x] source.asm\n");
  exit(2);
}

int main(int argc, char *argv[]) {
  const char *source = NULL;
  const char *listing_name = NULL;
  const char *binary_name = NULL;
  const char *s19_name = NULL;
  const char *pipbug_name = NULL;
  int pipbug_size = 16;
  long first = -1;
  long last = -1;
  long fill = 0;
  FILE *f;
  char text[MAX_LINE_LEN * 2];
  int errors = 0;
  int warnings = 0;
  int i;

  for (i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-x") == 0) {
      extended_symbols = 1;
      max_symbol_length = MAX_SYMLEN;
    } else if ((strcmp(argv[i], "-l") == 0) && (i + 1 < argc)) {
      listing_name = argv[++i];
    } else if ((strcmp(argv[i], "-o") == 0) && (i + 1 < argc)) {
      binary_name = argv[++i];
    } else if ((strcmp(argv[i], "-s") == 0) && (i + 1 < argc)) {
      s19_name = argv[++i];
    } else if ((strcmp(argv[i], "-p") == 0) && (i + 1 < argc)) {
      pipbug_name = argv[++i];
    } else if ((strcmp(argv[i], "-n") == 0) && (i + 1 < argc)) {
      pipbug_size = atoi(argv[++i]);
      if ((pipbug_size < 1) || (pipbug_size > 255))
        Usage();
    } else if ((strcmp(argv[i], "-b") == 0) && (i + 1 < argc)) {
      if (!ParseHex(argv[++i], &first))
        Usage();
    } else if ((strcmp(argv[i], "-e") == 0) && (i + 1 < argc)) {
      if (!ParseHex(argv[++i], &last))
        Usage();
    } else if ((strcmp(argv[i], "-f") == 0) && (i + 1 < argc)) {
      if (!ParseHex(argv[++i], &fill))
        Usage();
    } else if (argv[i][0] == '-') {
      Usage();
    } else if (source == NULL) {
      source = argv[i];
    } else {
      Usage();
    }
  }
  if (source == NULL)
    Usage();

  f = fopen(source, "r");
  if (f == NULL) {
    perror(source);
    return 2;
  }
  while (fgets(text, sizeof(text), f) != NULL) {
    size_t len = strlen(text);

    while ((len > 0) && ((text[len - 1] == '\n') || (text[len - 1] == '\r')))
      text[--len] = 0;
    if (line_count >= MAX_LINES) {
      fprintf(stderr, "as2650: too many lines\n");
      return 2;
    }
    lines[++line_count] = strdup(text);
  }
  fclose(f);

  if (listing_name != NULL) {
    listing = (strcmp(listing_name, "-") == 0) ? stdout : fopen(listing_name, "w");
    if (listing == NULL) {
      perror(listing_name);
      return 2;
    }
  }

  RunPass(1);
  RunPass(2);

  for (i = 1; i <= line_count; i++) {
    if (line_error[i] == 0)
      continue;
    if (line_error[i] == 'W')
      warnings++;
    else
      errors++;
    fprintf(stderr, "%s:%d: %s [%c]: %s\n   %s\n", source, i,
            (line_error[i] == 'W') ? "warning" : "error", line_error[i], line_message[i], lines[i]);
  }

  if (listing != NULL) {
    fprintf(listing, "\nTOTAL ERRORS %d, WARNINGS %d\n", errors, warnings);
    PrintSymbolTable();
    if (listing != stdout)
      fclose(listing);
  }
  if (errors == 0) {
    if (binary_name != NULL)
      WriteBinary(binary_name, first, last, (int) fill);
    if (s19_name != NULL)
      WriteS19(s19_name);
    if (pipbug_name != NULL)
      WritePipbug(pipbug_name, pipbug_size);
  } else if ((binary_name != NULL) || (s19_name != NULL) || (pipbug_name != NULL)) {
    fprintf(stderr, "as2650: %d error(s), no output file written\n", errors);
  }
  return (errors != 0);
}
