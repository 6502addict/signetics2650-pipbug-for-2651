// dis2650: Signetics 2650 disassembler producing a source for as2650 (TWIN syntax).
//
//   dis2650 [options] image.bin > source.asm
//
//   -a addr       address of the first byte of the image (hexadecimal), default 0
//   -e addr       entry point to follow (hexadecimal), may be repeated.  Default : the first byte
//   -d range:k    data range, start-end in hexadecimal (end included), k is the kind of data :
//                   s    zero terminated strings         DATA A'TEXT',0
//                   l    strings with a length byte      DATA 4,A'STEP'
//                   w    words, constants                ACON H'0500'
//                   p    words that are addresses        ACON LABEL     (the target is an entry point)
//                   j    BCTA,UN triples (1F hh ll)      BCTA,UN LABEL  (the target is an entry point)
//                   k    keyword table : text 0 [1F hh ll] ... ended by 0   (the targets are entry points)
//                   bN   bytes, N per line (default 8)   DATA H'01,02,03'
//   -n file       symbol file : one "address name" per line (hexadecimal address)
//   -N            no address / bytes in the comments
//   -v            report on stderr the paths that stopped on a conflict
//
// The listing assembles back to exactly the bytes of the image (it is the point of the tool) :
// whatever is not reached by the entry points and is not in a data range is written as bytes.
// The opcode 00 (LODZ R0) is disassembled as LODZ R0, as2650 assembles it back (with a warning),
// the Signetics assembler would have written IORZ R0 (60).
//
// Rules of the 2650 used here (Signetics 2650 user manual) :
//   relative address : 7 bit signed displacement from the address of the next instruction,
//                      the result stays in the 8K page of the instruction
//   absolute         : 13 bit address (non branch) or 15 bit (branch), bit 7 of the first byte = indirect,
//                      non branch : bits 6-5 = index mode 00 none, 01 auto increment, 10 auto decrement, 11 indexed
//
// Build :  cc -O2 -Wall -o dis2650 dis2650.c

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

#define SPACE 0x10000

// ---------------------------------------------------------------------------------------
//  Instruction decoding
// ---------------------------------------------------------------------------------------

typedef enum {
  F_IMPLIED,     // 1 byte, no operand
  F_REG,         // 1 byte, register in bits 1-0 : LODZ, RRR, DAR, WRTC ...
  F_COND,        // 1 byte, condition in bits 1-0 : RETC, RETE
  F_PSW,         // 2 bytes, immediate : CPSL, PPSU ...
  F_IMM,         // 2 bytes, register + immediate
  F_REL,         // 2 bytes, register + relative address
  F_RELCOND,     // 2 bytes, condition + relative address
  F_ABS,         // 3 bytes, register + absolute address, with indexing
  F_ABSBR,       // 3 bytes, register + 15 bit branch address
  F_ABSCOND,     // 3 bytes, condition + 15 bit branch address
  F_ZREL,        // 2 bytes, ZBRR / ZBSR
  F_BX           // 3 bytes, BXA / BSXA
} Format;

typedef struct {
  char        name[8];
  Format      format;
  int         reg;          // register or condition (bits 1-0)
  int         length;
  int         has_target;
  int         target;       // address referred to by the instruction
  int         indirect;
  int         index_mode;   // 0 none 1 + 2 - 3 indexed (F_ABS only)
  int         terminates;   // the flow does not continue after this instruction
  int         follows;      // the target is code
} Instruction;

static const char *group_names[8] = { "LOD", "EOR", "AND", "IOR", "ADD", "SUB", "STR", "COM" };

static unsigned char image[SPACE];
static int           in_image[SPACE];

static int Decode(int address, Instruction *ins) {
  int op = image[address];
  int low = op & 3;
  int next = (address + 1);

  memset(ins, 0, sizeof(*ins));
  ins->reg = low;
  ins->length = 1;

  // the 8 groups of 16 opcodes : Z, I, R, A
  if ((op & 0x10) == 0) {
    int group = op >> 5;
    int mode = (op >> 2) & 3;

    if (group == 2 && op == 0x40) { strcpy(ins->name, "HALT"); ins->format = F_IMPLIED; ins->terminates = 1; return 1; }
    if (group == 6 && op == 0xC0) { strcpy(ins->name, "NOP");  ins->format = F_IMPLIED; return 1; }
    if (group == 6 && mode == 1)  return 0;                       // there is no STRI
    sprintf(ins->name, "%s%c", group_names[group], "ZIRA"[mode]);
    switch (mode) {
      case 0: ins->format = F_REG; ins->length = 1; break;
      case 1: ins->format = F_IMM; ins->length = 2; break;
      case 2: ins->format = F_REL; ins->length = 2; break;
      default: ins->format = F_ABS; ins->length = 3; break;
    }
  } else {
    switch (op) {
      case 0x12: strcpy(ins->name, "SPSU"); ins->format = F_IMPLIED; return 1;
      case 0x13: strcpy(ins->name, "SPSL"); ins->format = F_IMPLIED; return 1;
      case 0x92: strcpy(ins->name, "LPSU"); ins->format = F_IMPLIED; return 1;
      case 0x93: strcpy(ins->name, "LPSL"); ins->format = F_IMPLIED; return 1;
      case 0x74: strcpy(ins->name, "CPSU"); ins->format = F_PSW; ins->length = 2; break;
      case 0x75: strcpy(ins->name, "CPSL"); ins->format = F_PSW; ins->length = 2; break;
      case 0x76: strcpy(ins->name, "PPSU"); ins->format = F_PSW; ins->length = 2; break;
      case 0x77: strcpy(ins->name, "PPSL"); ins->format = F_PSW; ins->length = 2; break;
      case 0xB4: strcpy(ins->name, "TPSU"); ins->format = F_PSW; ins->length = 2; break;
      case 0xB5: strcpy(ins->name, "TPSL"); ins->format = F_PSW; ins->length = 2; break;
      case 0x9B: strcpy(ins->name, "ZBRR"); ins->format = F_ZREL; ins->length = 2; ins->terminates = 1; break;
      case 0xBB: strcpy(ins->name, "ZBSR"); ins->format = F_ZREL; ins->length = 2; break;
      case 0x9F: strcpy(ins->name, "BXA");  ins->format = F_BX; ins->length = 3; ins->terminates = 1; break;
      case 0xBF: strcpy(ins->name, "BSXA"); ins->format = F_BX; ins->length = 3; break;
      default:
        switch (op & 0xFC) {
          case 0x14: strcpy(ins->name, "RETC"); ins->format = F_COND; ins->terminates = (low == 3); return 1;
          case 0x34: strcpy(ins->name, "RETE"); ins->format = F_COND; ins->terminates = (low == 3); return 1;
          case 0x18: strcpy(ins->name, "BCTR"); ins->format = F_RELCOND; ins->length = 2; ins->terminates = (low == 3); break;
          case 0x1C: strcpy(ins->name, "BCTA"); ins->format = F_ABSCOND; ins->length = 3; ins->terminates = (low == 3); break;
          case 0x38: strcpy(ins->name, "BSTR"); ins->format = F_RELCOND; ins->length = 2; break;
          case 0x3C: strcpy(ins->name, "BSTA"); ins->format = F_ABSCOND; ins->length = 3; break;
          case 0x58: strcpy(ins->name, "BRNR"); ins->format = F_REL; ins->length = 2; ins->follows = 1; break;
          case 0x5C: strcpy(ins->name, "BRNA"); ins->format = F_ABSBR; ins->length = 3; break;
          case 0x78: strcpy(ins->name, "BSNR"); ins->format = F_REL; ins->length = 2; ins->follows = 1; break;
          case 0x7C: strcpy(ins->name, "BSNA"); ins->format = F_ABSBR; ins->length = 3; break;
          case 0x98: if (low == 3) return 0; strcpy(ins->name, "BCFR"); ins->format = F_RELCOND; ins->length = 2; break;
          case 0x9C: if (low == 3) return 0; strcpy(ins->name, "BCFA"); ins->format = F_ABSCOND; ins->length = 3; break;
          case 0xB8: if (low == 3) return 0; strcpy(ins->name, "BSFR"); ins->format = F_RELCOND; ins->length = 2; break;
          case 0xBC: if (low == 3) return 0; strcpy(ins->name, "BSFA"); ins->format = F_ABSCOND; ins->length = 3; break;
          case 0xD8: strcpy(ins->name, "BIRR"); ins->format = F_REL; ins->length = 2; break;
          case 0xDC: strcpy(ins->name, "BIRA"); ins->format = F_ABSBR; ins->length = 3; break;
          case 0xF8: strcpy(ins->name, "BDRR"); ins->format = F_REL; ins->length = 2; break;
          case 0xFC: strcpy(ins->name, "BDRA"); ins->format = F_ABSBR; ins->length = 3; break;
          case 0x50: strcpy(ins->name, "RRR");  ins->format = F_REG; return 1;
          case 0xD0: strcpy(ins->name, "RRL");  ins->format = F_REG; return 1;
          case 0x94: strcpy(ins->name, "DAR");  ins->format = F_REG; return 1;
          case 0x30: strcpy(ins->name, "REDC"); ins->format = F_REG; return 1;
          case 0x70: strcpy(ins->name, "REDD"); ins->format = F_REG; return 1;
          case 0xB0: strcpy(ins->name, "WRTC"); ins->format = F_REG; return 1;
          case 0xF0: strcpy(ins->name, "WRTD"); ins->format = F_REG; return 1;
          case 0x54: strcpy(ins->name, "REDE"); ins->format = F_IMM; ins->length = 2; break;
          case 0xD4: strcpy(ins->name, "WRTE"); ins->format = F_IMM; ins->length = 2; break;
          case 0xF4: strcpy(ins->name, "TMI");  ins->format = F_IMM; ins->length = 2; break;
          default: return 0;                          // 10 11 90 91 B6 B7 C4-C7 : not an instruction
        }
    }
  }
  (void) next;

  if (address + ins->length > SPACE)
    return 0;

  // operands
  {
    int b1 = image[(address + 1) & 0xFFFF];
    int b2 = image[(address + 2) & 0xFFFF];
    int page = address & 0x6000;

    switch (ins->format) {
      case F_REL: case F_RELCOND: {
        int disp = b1 & 0x7F;

        if (disp & 0x40)
          disp -= 128;
        ins->target = page | ((address + 2 + disp) & 0x1FFF);
        ins->indirect = (b1 & 0x80) != 0;
        ins->has_target = 1;
        ins->follows = 1;
        break;
      }
      case F_ZREL: {
        int disp = b1 & 0x7F;

        if (disp & 0x40)
          disp -= 128;
        ins->target = disp & 0x1FFF;
        ins->indirect = (b1 & 0x80) != 0;
        ins->has_target = 1;
        ins->follows = 1;
        break;
      }
      case F_ABSBR: case F_ABSCOND: case F_BX: {
        int w = (b1 << 8) | b2;

        ins->target = w & 0x7FFF;
        ins->indirect = (w & 0x8000) != 0;
        ins->has_target = 1;
        ins->follows = (ins->format != F_BX);
        break;
      }
      case F_ABS: {
        int w = (b1 << 8) | b2;

        ins->target = page | (w & 0x1FFF);
        ins->indirect = (w & 0x8000) != 0;
        ins->index_mode = (w >> 13) & 3;
        ins->has_target = 1;
        break;
      }
      default:
        break;
    }
  }
  return ins->length;
}

// ---------------------------------------------------------------------------------------
//  The image, the data ranges, the symbols
// ---------------------------------------------------------------------------------------

typedef struct {
  int  start;
  int  end;         // included
  char kind;
  int  width;
} DataRange;

#define MAX_RANGES  256
#define MAX_ENTRIES 4096
#define MAX_NAMES   4096

static int       org = 0;
static int       image_end = 0;                 // first address after the image
static DataRange ranges[MAX_RANGES];
static int       range_count = 0;
static int       entries[MAX_ENTRIES];
static int       entry_count = 0;
static int       verbose = 0;
static int       with_comments = 1;

static struct { int address; char name[40]; } names[MAX_NAMES];
static int name_count = 0;

static int owner[SPACE];                        // address of the instruction that holds the byte, -1 if none
static int is_data[SPACE];

static void AddEntry(int address) {
  if (address >= org && address < image_end && entry_count < MAX_ENTRIES)
    entries[entry_count++] = address;
}

static const char *NameOf(int address) {
  int i;

  for (i = 0; i < name_count; i++)
    if (names[i].address == address)
      return names[i].name;
  return NULL;
}

// ---------------------------------------------------------------------------------------
//  Items : instructions and data in address order
// ---------------------------------------------------------------------------------------

typedef struct {
  int   address;
  int   length;
  char  kind;          // 'c' code, 's' string, 'l' length string, 'w' word, 'p' pointer, 'j' BCTA, 'b' bytes
  Instruction ins;
} Item;

static Item *items;
static int   item_count = 0;
static int   item_of[SPACE];                    // index of the item that holds the address

static int  label_needed[SPACE];                // item start that gets a label
static int  external[SPACE];                    // address outside the image that is referred to

static void AddItem(int address, int length, char kind, const Instruction *ins) {
  int i;

  items[item_count].address = address;
  items[item_count].length = length;
  items[item_count].kind = kind;
  if (ins != NULL)
    items[item_count].ins = *ins;
  for (i = 0; i < length; i++)
    item_of[address + i] = item_count;
  item_count++;
}

static int Word(int address) {
  return (image[address] << 8) | image[address + 1];
}

// the code reached by the entry points
static void Trace(void) {
  int *work = malloc(sizeof(int) * (SPACE + MAX_ENTRIES));
  int  count = 0;
  int  i;

  for (i = 0; i < entry_count; i++)
    work[count++] = entries[i];
  while (count > 0) {
    int address = work[--count];

    while (address >= org && address < image_end) {
      Instruction ins;
      int         length;
      int         k;
      int         clash = 0;

      if (owner[address] == address)
        break;                                   // already done
      length = Decode(address, &ins);
      if (length == 0 || address + length > image_end)
        break;
      for (k = 0; k < length; k++)
        if (owner[address + k] >= 0 || is_data[address + k])
          clash = 1;
      if (clash) {
        if (verbose)
          fprintf(stderr, "dis2650: path stopped at %04X (data or overlap)\n", address);
        break;
      }
      for (k = 0; k < length; k++)
        owner[address + k] = address;
      if (ins.has_target && !ins.indirect && ins.follows && ins.target >= org && ins.target < image_end)
        work[count++] = ins.target;
      if (ins.terminates)
        break;
      address += length;
    }
  }
  free(work);
}

// ---------------------------------------------------------------------------------------
//  Output
// ---------------------------------------------------------------------------------------

static char *Expression(int address, char *buffer) {
  const char *name;

  if (address < org || address >= image_end) {
    external[address & 0xFFFF] = 1;
    name = NameOf(address);
    if (name != NULL)
      sprintf(buffer, "%s", name);
    else
      sprintf(buffer, "X%04X", address);
    return buffer;
  }
  {
    int start = items[item_of[address]].address;

    label_needed[start] = 1;
    name = NameOf(start);
    if (name == NULL) {
      static char tmp[40];

      sprintf(tmp, "L%04X", start);
      name = tmp;
    }
    if (start == address)
      sprintf(buffer, "%s", name);
    else
      sprintf(buffer, "%s+%d", name, address - start);
  }
  return buffer;
}

static const char *CondName(int c) {
  static const char *names_c[4] = { "EQ", "GT", "LT", "UN" };

  return names_c[c & 3];
}

static void Hex(int value, int digits, char *buffer) {
  sprintf(buffer, "H'%0*X'", digits, value);
}

// text of the operand of an instruction ; the mnemonic with its ",R0" is written to mnemonic
static void InstructionText(const Instruction *ins, int address, char *mnemonic, char *operand) {
  char t[64];
  char tmp[64];
  int  b1 = image[address + 1];

  operand[0] = 0;
  strcpy(mnemonic, ins->name);
  switch (ins->format) {
    case F_IMPLIED:
      break;
    case F_REG:
      if (strcmp(ins->name, "RRR") == 0 || strcmp(ins->name, "RRL") == 0 || strcmp(ins->name, "DAR") == 0 ||
          strncmp(ins->name, "RED", 3) == 0 || strncmp(ins->name, "WRT", 3) == 0)
        sprintf(mnemonic, "%s,R%d", ins->name, ins->reg);
      else
        sprintf(operand, "R%d", ins->reg);
      break;
    case F_COND:
      sprintf(mnemonic, "%s,%s", ins->name, CondName(ins->reg));
      break;
    case F_PSW:
      Hex(b1, 2, operand);
      break;
    case F_IMM:
      sprintf(mnemonic, "%s,R%d", ins->name, ins->reg);
      Hex(b1, 2, operand);
      break;
    case F_REL:
      sprintf(mnemonic, "%s,R%d", ins->name, ins->reg);
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", Expression(ins->target, t));
      break;
    case F_RELCOND:
      sprintf(mnemonic, "%s,%s", ins->name, CondName(ins->reg));
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", Expression(ins->target, t));
      break;
    case F_ABSBR:
      sprintf(mnemonic, "%s,R%d", ins->name, ins->reg);
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", Expression(ins->target, t));
      break;
    case F_ABSCOND:
      sprintf(mnemonic, "%s,%s", ins->name, CondName(ins->reg));
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", Expression(ins->target, t));
      break;
    case F_BX:
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", Expression(ins->target, t));
      break;
    case F_ZREL:
      Hex(ins->target, 4, tmp);
      sprintf(operand, "%s%s", ins->indirect ? "*" : "", tmp);
      break;
    case F_ABS:
      Expression(ins->target, t);
      if (ins->index_mode == 0) {
        sprintf(mnemonic, "%s,R%d", ins->name, ins->reg);
        sprintf(operand, "%s%s", ins->indirect ? "*" : "", t);
      } else {
        sprintf(mnemonic, "%s,R0", ins->name);
        sprintf(operand, "%s%s,R%d%s", ins->indirect ? "*" : "", t, ins->reg,
                ins->index_mode == 1 ? ",+" : (ins->index_mode == 2 ? ",-" : ""));
      }
      break;
  }
}

// a string as A'TEXT',n,... ; the characters that cannot be in A'' are written as decimal numbers
static void StringText(const unsigned char *text, int length, int terminator, char *out) {
  int i;
  int in_quote = 0;
  int first = 1;

  out[0] = 0;
  for (i = 0; i < length; i++) {
    int c = text[i];

    if (c >= 32 && c < 127 && c != '\'') {
      if (!in_quote) {
        if (!first) strcat(out, ",");
        strcat(out, "A'");
        in_quote = 1;
      }
      {
        size_t n = strlen(out);

        out[n] = (char) c;
        out[n + 1] = 0;
      }
    } else {
      char number[16];

      if (in_quote) { strcat(out, "'"); in_quote = 0; }
      if (!first) strcat(out, ",");
      sprintf(number, "%d", c);
      strcat(out, number);
    }
    first = 0;
  }
  if (in_quote) strcat(out, "'");
  if (terminator >= 0) {
    char number[16];

    if (!first) strcat(out, ",");
    sprintf(number, "%d", terminator);
    strcat(out, number);
  }
}

static void Line(int address, const char *label, const char *op, const char *operand, int length) {
  char comment[64];
  int  i;
  int  pos;

  comment[0] = 0;
  if (with_comments) {
    pos = sprintf(comment, "%04X ", address);
    for (i = 0; i < length && i < 8; i++)
      pos += sprintf(comment + pos, " %02X", image[address + i]);
    if (length > 8)
      strcat(comment, " ..");
  }
  printf("%-8s %-8s %-26s %s\n", label, op, operand, comment);
}


int main(int argc, char **argv) {
  const char *file = NULL;
  const char *name_file = NULL;
  char       *range_args[MAX_RANGES];
  int         range_arg_count = 0;
  int         i;
  FILE       *f;
  long        size;

  for (i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-a") == 0 && i + 1 < argc)
      org = (int) strtol(argv[++i], NULL, 16);
    else if (strcmp(argv[i], "-e") == 0 && i + 1 < argc)
      entries[entry_count++] = (int) strtol(argv[++i], NULL, 16);
    else if (strcmp(argv[i], "-d") == 0 && i + 1 < argc && range_arg_count < MAX_RANGES)
      range_args[range_arg_count++] = argv[++i];
    else if (strcmp(argv[i], "-n") == 0 && i + 1 < argc)
      name_file = argv[++i];
    else if (strcmp(argv[i], "-N") == 0)
      with_comments = 0;
    else if (strcmp(argv[i], "-v") == 0)
      verbose = 1;
    else if (argv[i][0] != '-')
      file = argv[i];
    else {
      fprintf(stderr, "dis2650: unknown option %s\n", argv[i]);
      return 1;
    }
  }
  if (file == NULL) {
    fprintf(stderr, "usage: dis2650 [-a org] [-e entry]... [-d start-end:kind]... [-n symbols] [-N] [-v] image.bin\n");
    return 1;
  }
  f = fopen(file, "rb");
  if (f == NULL) {
    perror(file);
    return 1;
  }
  size = (long) fread(image + org, 1, SPACE - org, f);
  fclose(f);
  if (size <= 0) {
    fprintf(stderr, "dis2650: empty image\n");
    return 1;
  }
  image_end = org + (int) size;
  memset(in_image, 0, sizeof(in_image));
  for (i = org; i < image_end; i++)
    in_image[i] = 1;

  // symbols
  if (name_file != NULL) {
    char  text[256];

    f = fopen(name_file, "r");
    if (f == NULL) {
      perror(name_file);
      return 1;
    }
    while (fgets(text, sizeof(text), f) != NULL && name_count < MAX_NAMES) {
      unsigned a;
      char     n[40];

      if (sscanf(text, "%x %39s", &a, n) == 2) {
        names[name_count].address = (int) a;
        strcpy(names[name_count].name, n);
        name_count++;
      }
    }
    fclose(f);
  }

  // data ranges
  for (i = 0; i < range_arg_count; i++) {
    unsigned s, e;
    char     k;
    int      w = 8;
    int      n;

    n = sscanf(range_args[i], "%x-%x:%c%d", &s, &e, &k, &w);
    if (n < 3 || strchr("slwpjkb", k) == NULL || e < s || (int) e >= image_end || (int) s < org) {
      fprintf(stderr, "dis2650: bad data range %s\n", range_args[i]);
      return 1;
    }
    if (n < 4 || w < 1)
      w = 8;
    ranges[range_count].start = (int) s;
    ranges[range_count].end = (int) e;
    ranges[range_count].kind = k;
    ranges[range_count].width = w;
    range_count++;
  }
  if (entry_count == 0)
    entries[entry_count++] = org;

  for (i = 0; i < SPACE; i++) {
    owner[i] = -1;
    item_of[i] = -1;
  }
  for (i = 0; i < range_count; i++) {
    int a;

    for (a = ranges[i].start; a <= ranges[i].end; a++)
      is_data[a] = 1;
  }

  // entry points hidden in the tables
  for (i = 0; i < range_count; i++) {
    int a;
    int s = ranges[i].start;
    int e = ranges[i].end;

    switch (ranges[i].kind) {
      case 'p':
        for (a = s; a + 1 <= e; a += 2)
          AddEntry(Word(a));
        break;
      case 'j':
        for (a = s; a + 2 <= e; a += 3)
          if (image[a] == 0x1F)
            AddEntry(Word(a + 1) & 0x7FFF);
        break;
      case 'k':
        a = s;
        while (a <= e && image[a] != 0) {
          while (a <= e && image[a] != 0) a++;
          a++;
          if (a + 2 <= e && image[a] == 0x1F) {
            AddEntry(Word(a + 1) & 0x7FFF);
            a += 3;
          }
        }
        break;
      default:
        break;
    }
  }

  items = malloc(sizeof(Item) * SPACE);
  Trace();

  // build the items in address order
  {
    int a = org;

    while (a < image_end) {
      if (owner[a] == a) {
        Instruction ins;
        int         length = Decode(a, &ins);

        AddItem(a, length, 'c', &ins);
        a += length;
        continue;
      }
      if (is_data[a]) {
        int r;

        for (r = 0; r < range_count; r++)
          if (a >= ranges[r].start && a <= ranges[r].end)
            break;
        {
          int s = ranges[r].start;
          int e = ranges[r].end;
          int p = s;

          switch (ranges[r].kind) {
            case 's': case 'l':
              while (p <= e) {
                int length;

                if (ranges[r].kind == 's') {
                  int q = p;

                  while (q <= e && image[q] != 0) q++;
                  if (q > e) q = e;
                  length = q - p + 1;
                } else {
                  length = image[p] + 1;
                  if (p + length - 1 > e) length = e - p + 1;
                }
                AddItem(p, length, ranges[r].kind, NULL);
                p += length;
              }
              break;
            case 'w': case 'p':
              while (p + 1 <= e) { AddItem(p, 2, ranges[r].kind, NULL); p += 2; }
              if (p <= e) AddItem(p, 1, 'b', NULL);
              break;
            case 'j':
              while (p + 2 <= e) { AddItem(p, 3, 'j', NULL); p += 3; }
              while (p <= e) { AddItem(p, 1, 'b', NULL); p++; }
              break;
            case 'k':
              while (p <= e) {
                if (image[p] == 0) { AddItem(p, 1, 'b', NULL); p++; break; }
                {
                  int q = p;

                  while (q <= e && image[q] != 0) q++;
                  if (q > e) q = e;
                  AddItem(p, q - p + 1, 's', NULL);
                  p = q + 1;
                }
                if (p + 2 <= e && image[p] == 0x1F) { AddItem(p, 3, 'j', NULL); p += 3; }
              }
              while (p <= e) { AddItem(p, 1, 'b', NULL); p++; }
              break;
            default: {
              int w = ranges[r].width;

              while (p <= e) {
                int n = (e - p + 1 < w) ? e - p + 1 : w;

                AddItem(p, n, 'b', NULL);
                p += n;
              }
            }
          }
          a = e + 1;
        }
        continue;
      }
      // bytes that nothing reaches, up to the next code or data byte
      {
        int p = a;

        while (p < image_end && owner[p] < 0 && !is_data[p] && p - a < 8)
          p++;
        AddItem(a, p - a, 'b', NULL);
        a = p;
      }
    }
  }

  // pass 1 : find the labels (the text is produced twice, the first one is thrown away)
  {
    int pass;

    for (pass = 0; pass < 2; pass++) {
      int   k;

      if (pass == 1) {
        printf("*  Disassembly of %s by dis2650, org %04X, %d bytes\n*\n", file, org, (int) size);
        printf("R0       EQU     0\nR1       EQU     1\nR2       EQU     2\nR3       EQU     3\n");
        printf("EQ       EQU     0\nGT       EQU     1\nLT       EQU     2\nUN       EQU     3\n*\n");
        {
          int a;
          int printed = 0;

          for (a = 0; a < SPACE; a++)
            if (external[a]) {
              const char *n = NameOf(a);

              if (n != NULL)
                printf("%-8s EQU     H'%04X'\n", n, a);
              else
                printf("X%04X    EQU     H'%04X'\n", a, a);
              printed = 1;
            }
          if (printed)
            printf("*\n");
        }
        printf("         ORG     H'%04X'\n", org);
      }
      for (k = 0; k < item_count; k++) {
        Item *it = &items[k];
        char  label[40];
        char  mnemonic[64];
        char  operand[256];
        char  t[64];
        int   a = it->address;

        label[0] = 0;
        if (pass == 1 && label_needed[a]) {
          const char *n = NameOf(a);

          if (n != NULL) strcpy(label, n); else sprintf(label, "L%04X", a);
        } else if (pass == 1 && NameOf(a) != NULL)
          strcpy(label, NameOf(a));
        mnemonic[0] = operand[0] = 0;
        switch (it->kind) {
          case 'c':
            InstructionText(&it->ins, a, mnemonic, operand);
            break;
          case 's': {
            strcpy(mnemonic, "DATA");
            StringText(image + a, it->length - 1, image[a + it->length - 1] == 0 ? 0 : -1, operand);
            if (image[a + it->length - 1] != 0)
              StringText(image + a, it->length, -1, operand);
            break;
          }
          case 'l':
            strcpy(mnemonic, "DATA");
            sprintf(operand, "%d", image[a]);
            if (it->length > 1) {
              StringText(image + a + 1, it->length - 1, -1, t);
              strcat(operand, ",");
              strcat(operand, t);
            }
            break;
          case 'w':
            strcpy(mnemonic, "ACON");
            Hex(Word(a), 4, operand);
            break;
          case 'p':
            strcpy(mnemonic, "ACON");
            Expression(Word(a), operand);
            break;
          case 'j':
            strcpy(mnemonic, "BCTA,UN");
            Expression(Word(a + 1) & 0x7FFF, operand);
            break;
          default: {
            int n;
            int pos;

            strcpy(mnemonic, "DATA");
            pos = sprintf(operand, "H'");
            for (n = 0; n < it->length; n++)
              pos += sprintf(operand + pos, "%s%02X", n ? "," : "", image[a + n]);
            strcat(operand, "'");
          }
        }
        if (pass == 1)
          Line(a, label, mnemonic, operand, it->length);
      }
      if (pass == 1)
        printf("         END\n");
    }
  }
  return 0;
}
