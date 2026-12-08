#include <stdlib.h>
#include <string.h>
#include "calc.h"

size_t length(const char *s) { return strlen(s); }

int oob(int n) {
  int *a = malloc(sizeof(int) * (size_t)n);
  int r = a[n];
  free(a);
  return r;
}

void crash(void) { volatile int *p = 0; *p = 1; }

int64_t sum3(int64_t a, int64_t b, int64_t c) { return add(add(a, b), c); }

static void announce(void) __attribute__((constructor));
static void announce(void) {}

void divmod(int a, int b, int *q, int *r) {
  *q = a / b;
  *r = a % b;
}
