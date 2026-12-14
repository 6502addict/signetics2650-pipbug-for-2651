#pragma once

// ── Output mode ───────────────────────────────────────────────────────────────
#define SERIAL         0
#define KBD_OUTPUT     SERIAL

// ── Terminal type ─────────────────────────────────────────────────────────────
#define KBD_TERM       TERM_DATANETICS  // TERM_TVI950, TERM_DATANETICS, TERM_APPLE2

// ── Language ──────────────────────────────────────────────────────────────────
#define KBD_LANG       LANG_EN          // LANG_FR, LANG_EN

// ── Serial mode ───────────────────────────────────────────────────────────────
#if KBD_OUTPUT == SERIAL
#define UART_ID        uart0
#define UART_TX_PIN    0
#define UART_RX_PIN    1
#define UART_BAUD      9600
#endif

