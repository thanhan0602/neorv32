#include <neorv32.h>

#define ITERATIONS 512u
#define SEED 0x935bd421u

// Dependent instructions keep the measured work in the CPU and out of memory.
static __attribute__((noinline, noclone)) uint32_t shift_kernel(uint32_t n, uint32_t count) {
  uint32_t x = SEED, y, z;
  for (uint32_t i = 0; i < n; ++i) {
    __asm__ volatile ("sll %1,%0,%3\n\tsra %2,%0,%3\n\txor %0,%1,%2\n\t"
                      "srl %1,%0,%3\n\txor %0,%0,%1\n\taddi %0,%0,37"
                      : "+&r"(x), "=&r"(y), "=&r"(z) : "r"(count));
  }
  return x;
}

static __attribute__((noinline, noclone)) uint32_t mul_kernel(uint32_t n, uint32_t operand) {
  uint32_t x = SEED, low, high;
  for (uint32_t i = 0; i < n; ++i) {
    __asm__ volatile ("mul %1,%0,%3\n\tmulh %2,%0,%3\n\txor %0,%1,%2\n\taddi %0,%0,37"
                      : "+&r"(x), "=&r"(low), "=&r"(high) : "r"(operand));
  }
  return x;
}

typedef uint32_t (*kernel_t)(uint32_t, uint32_t);
static int measure(const char *name, kernel_t run, uint32_t arg, uint32_t expected) {
  run(8, arg); // warm instruction cache
  uint32_t before_i = neorv32_cpu_csr_read(CSR_MINSTRET);
  uint32_t before_c = neorv32_cpu_csr_read(CSR_MCYCLE);
  uint32_t result = run(ITERATIONS, arg);
  uint32_t cycles = neorv32_cpu_csr_read(CSR_MCYCLE) - before_c;
  uint32_t instructions = neorv32_cpu_csr_read(CSR_MINSTRET) - before_i;
  neorv32_uart0_printf("%s cycles=%u inst=%u sum=%x %s\r\n", name, cycles, instructions,
                       result, result == expected ? "PASS" : "FAIL");
  return result == expected;
}

int main(void) {
  neorv32_uart0_setup(115200, 0, 0);
  neorv32_cpu_csr_write(CSR_MCOUNTINHIBIT, 0);
  for (;;) {
    neorv32_uart0_puts("ALU_BEGIN\r\n");
    int ok = measure("shift01", shift_kernel, 1, 0x6279189cu);
    ok &= measure("shift04", shift_kernel, 4, 0xa3ee66c9u);
    ok &= measure("shift16", shift_kernel, 16, 0xbd66ab45u);
    ok &= measure("shift31", shift_kernel, 31, 0x23u);
    ok &= measure("multiply", mul_kernel, 0x9e3779b1u, 0x8e0b83ddu);
    neorv32_uart0_puts(ok ? "ALU_PASS\r\n" : "ALU_FAIL\r\n");
    neorv32_aux_delay_ms(100000000, 250);
  }
}
