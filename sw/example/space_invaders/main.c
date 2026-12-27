#include <neorv32.h>

#define LCD_CS 0
#define LCD_DC 1
#define LCD_RESET 2
#define LCD_WIDTH 240
#define LCD_HEIGHT 240
#define ALIEN_W 12
#define ALIEN_H 9
#define SHIP_TOP 218
#define ENEMY_MIN 6
#define ENEMY_MAX 18
#define SPAWN_COLS 6
#define SPAWN_SLOTS (SPAWN_COLS * 4)
#define LANE_WIDTH (LCD_WIDTH / SPAWN_COLS)

#ifdef SPACE_INVADERS_OOO_TEST
// Custom NEORV32 event: a younger ALU completes before the head LW response.
#define OOO_EARLY_EVENT (1u << 11)
#define OOO_COUNTER_INHIBIT (1u << 3)
static uint32_t ooo_previous;

static void ooo_counter_init(void) {
  uint32_t inhibit = neorv32_cpu_csr_read(CSR_MCOUNTINHIBIT);
  neorv32_cpu_csr_write(CSR_MCOUNTINHIBIT, inhibit | OOO_COUNTER_INHIBIT);
  neorv32_cpu_csr_write(CSR_MHPMEVENT3, OOO_EARLY_EVENT);
  neorv32_cpu_csr_write(CSR_MHPMCOUNTER3, 0);
  ooo_previous = 0;
  neorv32_cpu_csr_write(CSR_MCOUNTINHIBIT, inhibit & ~OOO_COUNTER_INHIBIT);
}

static void ooo_counter_report(void) {
  uint32_t now = neorv32_cpu_csr_read(CSR_MHPMCOUNTER3);
  uint32_t delta = now - ooo_previous;
  neorv32_uart_printf(NEORV32_UART0, "SPACE_INVADERS_OOO total=%x delta=%x\n", now, delta);
  // Do not include the UART report itself in the next measurement interval.
  ooo_previous = neorv32_cpu_csr_read(CSR_MHPMCOUNTER3);
}
#endif

static void delay_ms(uint32_t milliseconds) {
  neorv32_aux_delay_ms(neorv32_sysinfo_clockspeed(), milliseconds);
}

static void lcd_command(uint8_t command) {
  neorv32_gpio_pin_set(LCD_DC, 0);
  neorv32_spi_transfer(command);
}

static void lcd_data(uint8_t value) {
  neorv32_gpio_pin_set(LCD_DC, 1);
  neorv32_spi_transfer(value);
}

static void lcd_data16(uint16_t value) {
  lcd_data((uint8_t)(value >> 8));
  lcd_data((uint8_t)value);
}

static void lcd_init(void) {
  static const uint8_t sequence[] = {
    0x36, 1, 0x00,
    0x3a, 1, 0x55,
    0xb2, 5, 0x0c, 0x0c, 0x00, 0x33, 0x33,
    0xb7, 1, 0x35,
    0xbb, 1, 0x19,
    0xc0, 1, 0x2c,
    0xc2, 2, 0x01, 0xff,
    0xc3, 1, 0x12,
    0xc4, 1, 0x20,
    0xc6, 1, 0x0f,
    0xd0, 2, 0xa4, 0xa1,
    0xe0, 14, 0xd0, 0x04, 0x0d, 0x11, 0x13, 0x2b, 0x3f,
              0x54, 0x4c, 0x18, 0x0d, 0x0b, 0x1f, 0x23,
    0xe1, 14, 0xd0, 0x04, 0x0c, 0x11, 0x13, 0x2c, 0x3f,
              0x44, 0x51, 0x2f, 0x1f, 0x1f, 0x20, 0x23,
    0x21, 0
  };

  neorv32_gpio_pin_set(LCD_RESET, 1);
  delay_ms(1);
  neorv32_gpio_pin_set(LCD_RESET, 0);
  delay_ms(1);
  neorv32_gpio_pin_set(LCD_RESET, 1);
  delay_ms(120);
  neorv32_gpio_pin_set(LCD_CS, 0);

  uint32_t offset = 0;
  while (offset < sizeof(sequence)) {
    uint8_t command = sequence[offset++];
    uint8_t count = sequence[offset++];
    lcd_command(command);
    while (count != 0) {
      lcd_data(sequence[offset++]);
      count--;
    }
  }

  lcd_command(0x11);
  delay_ms(120);
  lcd_command(0x29);
  delay_ms(20);
  neorv32_gpio_pin_set(LCD_CS, 1);
}

// Update only the rectangles touched by moving objects.
static void rect(int x, int y, int w, int h, uint16_t color) {
  neorv32_gpio_pin_set(LCD_CS, 0);
  lcd_command(0x2a); lcd_data16(x); lcd_data16(x+w-1);
  lcd_command(0x2b); lcd_data16(y); lcd_data16(y+h-1);
  lcd_command(0x2c);
  neorv32_gpio_pin_set(LCD_DC, 1);
  for (int i=0; i<w*h; i++) {
    while (neorv32_spi_tx_full()) {}
    neorv32_spi_put_tx_nonblocking(color >> 8);
    while (neorv32_spi_tx_full()) {}
    neorv32_spi_put_tx_nonblocking(color);
  }
  while (neorv32_spi_busy()) {}
  neorv32_gpio_pin_set(LCD_CS, 1);
}

typedef struct {
  int x, y, lane, dx;
  unsigned style, phase;
  uint16_t color;
  unsigned alive;
} enemy_t;

static uint32_t rng_state = 0x9e3779b9u;

static void rng_mix_input_timing(void) {
  rng_state ^= neorv32_cpu_csr_read(CSR_MCYCLE);
  if (!rng_state) rng_state = 0x9e3779b9u;
}

static unsigned random_below(unsigned limit) {
  rng_state ^= rng_state << 13;
  rng_state ^= rng_state >> 17;
  rng_state ^= rng_state << 5;
  return rng_state % limit;
}

static unsigned spawn_enemies(enemy_t enemies[ENEMY_MAX]) {
  static const uint16_t palette[] = {0x07e0, 0xf800, 0xfd20, 0xf81f, 0x07ff, 0xffff};
  unsigned slots[SPAWN_SLOTS];
  unsigned count = ENEMY_MIN + random_below(ENEMY_MAX - ENEMY_MIN + 1);
  for (unsigned i = 0; i < SPAWN_SLOTS; i++) slots[i] = i;
  for (unsigned i = 0; i < count; i++) {
    // Partially shuffle distinct spawn cells, then add jitter inside each cell.
    unsigned j = i + random_below(SPAWN_SLOTS - i);
    unsigned slot = slots[j];
    slots[j] = slots[i];
    slots[i] = slot;
    enemy_t *e = &enemies[i];
    e->lane = (int)(slot % SPAWN_COLS) * LANE_WIDTH;
    e->x = e->lane + (int)random_below(LANE_WIDTH - ALIEN_W + 1);
    e->y = 8 + (int)(slot / SPAWN_COLS) * 24 + (int)random_below(12);
    e->style = random_below(3);
    e->phase = random_below(4);
    int speed = 2 + (int)random_below(4);
    e->dx = random_below(2) ? speed : -speed;
    e->color = palette[random_below(sizeof(palette) / sizeof(palette[0]))];
    e->alive = 1;
  }
  return count;
}

static void advance_enemy(enemy_t *e) {
  e->phase = (e->phase + 1) & 3u;
  // Sweep and drop on a bounce, zigzag down, or pause before a dive.
  int drop = e->style == 1 ? 2 : (e->style == 2 && !e->phase ? 9 : 0);
  if (e->style != 2 || (e->phase & 1u)) {
    int left = e->lane;
    int right = left + LANE_WIDTH - ALIEN_W;
    int next = e->x + e->dx;
    if (next < left || next > right) {
      next = next < left ? left : right;
      e->dx = -e->dx;
      if (e->style == 0) drop = 6;
    }
    e->x = next;
  }
  e->y += drop;
  if (e->y > SHIP_TOP - ALIEN_H) e->y = SHIP_TOP - ALIEN_H;
}

static void alien(const enemy_t *e) {
  int x = e->x, y = e->y;
  rect(x+2,y,8,3,e->color);
  rect(x,y+3,ALIEN_W,4,e->color);
  rect(x,y+7,3,2,e->color);
  rect(x+9,y+7,3,2,e->color);
}

static void ship(int x) {
  rect(x,222,16,5,0x07ff);
  rect(x+6,218,4,4,0xffff);
}

static void round_play(void) {
  enemy_t enemies[ENEMY_MAX];
  unsigned count = spawn_enemies(enemies), alive = count;
  int x=112, bx=0, by=-1, tick=0, reached_ship=0;
  rect(0,0,LCD_WIDTH,LCD_HEIGHT,0);
  ship(x);
  for (unsigned i=0;i<count;i++) alien(&enemies[i]);
  while (alive && !reached_ship) {
#ifdef SPACE_INVADERS_OOO_TEST
    unsigned pins;
    int move_left, move_right, fire_x;
    // Keep the actual movement and firing calculations independent of GPIO.
    // Use a single read of PORT_IN and no artificial delay or dummy ALU work.
    __asm__ volatile (
      "lw %[pins], 0(%[gpio])\n\t"
      "addi %[left], %[x], -3\n\t"
      "addi %[right], %[x], 3\n\t"
      "addi %[fire], %[x], 7"
      : [pins] "=&r" (pins), [left] "=&r" (move_left),
        [right] "=&r" (move_right), [fire] "=&r" (fire_x)
      : [gpio] "r" (&NEORV32_GPIO->PORT_IN), [x] "r" (x)
      : "memory");
    unsigned keys=(~pins >> 3) & 7;
#else
    unsigned keys=(~neorv32_gpio_port_get() >> 3) & 7;
#endif
    while (neorv32_uart_rx_avail(NEORV32_UART0)) {
      switch (neorv32_uart0_getc()) {
        case 'a': case 'A': keys |= 1; break;
        case 'd': case 'D': keys |= 2; break;
        case ' ': keys |= 4; break;
        case 'r': case 'R': rng_mix_input_timing(); return;
        case '?': neorv32_uart0_puts("Space Invaders: A/D move, SPACE fire, R restart\r\n"); break;
      #ifdef SPACE_INVADERS_OOO_TEST
        case 'p': case 'P': ooo_counter_report(); break;
      #endif
      }
    }
  #ifdef SPACE_INVADERS_OOO_TEST
    int nx = (keys & 3u) == 1u ? move_left : (keys & 3u) == 2u ? move_right : x;
  #else
    int nx=x+3*((int)((keys>>1)&1)-(int)(keys&1));
  #endif
    if (nx>=0 && nx<=224 && nx!=x) {
      rect(x,218,16,9,0); x=nx; ship(x);
    }
    if (by>=0) { rect(bx,by,2,4,0); by-=4; }
  #ifdef SPACE_INVADERS_OOO_TEST
    else if (keys&4) { bx=fire_x + ((nx>=0 && nx<=224) ? ((keys&3u)==1u ? -3 : (keys&3u)==2u ? 3 : 0) : 0); by=214; }
  #else
    else if (keys&4) { bx=x+7; by=214; }
  #endif
    int redraw_enemies = 0;
    if (++tick==8) {
      tick=0;
      redraw_enemies = 1;
      for (unsigned i=0;i<count;i++) {
        enemy_t *e = &enemies[i];
        if (e->alive) rect(e->x,e->y,ALIEN_W,ALIEN_H,0);
      }
      for (unsigned i=0;i<count;i++) if (enemies[i].alive) advance_enemy(&enemies[i]);
    }
    for (unsigned i=0;by>=0 && i<count;i++) {
      enemy_t *e = &enemies[i];
      if (e->alive && bx+2>e->x && bx<e->x+ALIEN_W && by+4>e->y && by<e->y+ALIEN_H) {
        e->alive = 0;
        alive--;
        if (!redraw_enemies) rect(e->x,e->y,ALIEN_W,ALIEN_H,0);
        redraw_enemies = 1;
        by=-1;
      }
    }
    if (redraw_enemies) {
      for (unsigned i=0;i<count;i++) {
        enemy_t *e = &enemies[i];
        if (!e->alive) continue;
        alien(e);
        if (e->y + ALIEN_H >= SHIP_TOP) reached_ship = 1;
      }
    }
    if (by>=0) rect(bx,by,2,4,0xffe0);
    delay_ms(18);
  }
  rect(0,230,240,6,alive ? 0xf800 : 0x07e0);
  delay_ms(1200);
}

int main(void) {
  neorv32_gpio_port_set(7);
  neorv32_spi_setup(CLK_PRSC_8,0,1,1);
  neorv32_uart0_setup(115200, 0, 0);
  lcd_init();
  rng_mix_input_timing();
#ifdef SPACE_INVADERS_OOO_TEST
  ooo_counter_init();
#endif
  while (1) round_play();
}
