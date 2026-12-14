#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <ctype.h>

// s192bin: convert a Motorola S-record file into a raw binary file
//
//   usage: s192bin input.s19 output.bin [start [end]]
//
//   Without start and end, the binary goes from the lowest to the highest address
//   found in the file.  With them (hexadecimal), the binary is exactly that range,
//   which is what an EEPROM image needs (for example F800 FFFF).
//   The bytes that are not in the file are $FF.
//
//   S1 S2 S3 records (16, 24 and 32 bit addresses) are read, the checksum is verified.
//   S0 (header), S5 S6 (count) and S7 S8 S9 (start address) are ignored.

#define MEMORY_SIZE  0x1000000       // 16 MB: the biggest S2 address space
#define FILL_BYTE    0xFF
#define MAX_LINE     1024

static uint8_t  memory[MEMORY_SIZE];
static uint8_t  used[MEMORY_SIZE];

static int HexDigit(int c) {
  if ((c >= '0') && (c <= '9'))
    return c - '0';
  if ((c >= 'A') && (c <= 'F'))
    return c - 'A' + 10;
  if ((c >= 'a') && (c <= 'f'))
    return c - 'a' + 10;
  return -1;
}

static int HexByte(const char *s) {
  int high = HexDigit(s[0]);
  int low  = HexDigit(s[1]);

  if ((high < 0) || (low < 0))
    return -1;
  return (high << 4) | low;
}

int main(int argc, char **argv) {
  FILE          *input, *output;
  char           line[MAX_LINE];
  uint8_t        record[256];
  int            line_number = 0;
  unsigned long  lowest = 0xFFFFFFFF;
  unsigned long  highest = 0;
  unsigned long  start, end, address, i;
  int            type, count, address_size, value, k;
  unsigned       sum;
  size_t         length;

  if ((argc < 3) || (argc > 5)) {
    fprintf(stderr, "usage: %s input.s19 output.bin [start [end]]\n", argv[0]);
    return 1;
  }
  if ((input = fopen(argv[1], "r")) == NULL) {
    fprintf(stderr, "cannot open %s\n", argv[1]);
    return 1;
  }
  while (fgets(line, sizeof(line), input) != NULL) {
    line_number++;
    length = strlen(line);
    while ((length > 0) && isspace((unsigned char) line[length - 1]))
      line[--length] = '\0';
    if (length == 0)
      continue;
    if ((line[0] != 'S') && (line[0] != 's')) {
      fprintf(stderr, "%s:%d: not an S-record\n", argv[1], line_number);
      return 1;
    }
    type = line[1] - '0';
    if ((type != 1) && (type != 2) && (type != 3))
      continue;
    address_size = type + 1;
    if ((count = HexByte(line + 2)) < 0 || (length != 4 + 2 * (size_t) count) || (count < address_size + 1)) {
      fprintf(stderr, "%s:%d: bad record length\n", argv[1], line_number);
      return 1;
    }
    sum = count;
    for (k = 0; k < count; k++) {
      if ((value = HexByte(line + 4 + 2 * k)) < 0) {
	fprintf(stderr, "%s:%d: bad hexadecimal digit\n", argv[1], line_number);
	return 1;
      }
      record[k] = value;
      sum += value;
    }
    if ((sum & 0xFF) != 0xFF) {
      fprintf(stderr, "%s:%d: checksum error\n", argv[1], line_number);
      return 1;
    }
    address = 0;
    for (k = 0; k < address_size; k++)
      address = (address << 8) | record[k];
    for (k = address_size; k < count - 1; k++) {
      i = address + (k - address_size);
      memory[i] = record[k];
      used[i] = 1;
      if (i < lowest)
	lowest = i;
      if (i > highest)
	highest = i;
    }
  }
  fclose(input);
  if (lowest > highest) {
    fprintf(stderr, "%s: no data\n", argv[1]);
    return 1;
  }
  start = (argc > 3) ? strtoul(argv[3], NULL, 16) : lowest;
  end   = (argc > 4) ? strtoul(argv[4], NULL, 16) : highest;
  if ((end < start) || (end >= MEMORY_SIZE)) {
    fprintf(stderr, "bad range %lX-%lX\n", start, end);
    return 1;
  }
  if ((output = fopen(argv[2], "wb")) == NULL) {
    fprintf(stderr, "cannot create %s\n", argv[2]);
    return 1;
  }
  for (i = start; i <= end; i++)
    fputc(used[i] ? memory[i] : FILL_BYTE, output);
  fclose(output);
  printf("%lu bytes written, $%04lX to $%04lX (file has data from $%04lX to $%04lX)\n",
	 end - start + 1, start, end, lowest, highest);
  return 0;
}
