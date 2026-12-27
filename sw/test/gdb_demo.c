// gdb_demo.c — a program to try GDB on, with a bug to find.
//   make gdb PROG=gdb_demo         (on the board; then e.g. break main, continue)
//   make load PROG=gdb_demo        (the same program without GDB)
//
// It asks how many of each item to buy, prints the bill, takes 10% off and
// prints the total. The total is a few cents short. With GDB: run it once and
// look at the bill, then stop inside the function that computes the total
// (break <function>), step through it and print what it computes.
#include "soc.h"

struct item {
    const char *name;
    int price;                          // in cents
};

static const struct item shop[] = {
    { "apples", 45 }, { "bread", 210 }, { "cheese", 390 }, { "coffee", 525 },
};
#define N_ITEMS ((int)(sizeof shop / sizeof shop[0]))

static void print_money(int cents)
{
    printf("%3d.%02d", cents / 100, cents % 100);
}

static int line_total(const struct item *it, int qty)
{
    return it->price * qty;
}

static int subtotal(int qty)
{
    int sum = 0;
    for (int i = 0; i < N_ITEMS; i++) {
        int t = line_total(&shop[i], qty);
        printf("  %d x %-7s ", qty, shop[i].name);
        print_money(t);
        printf("\n");
        sum += t;
    }
    return sum;
}

static int with_discount(int cents, int percent)
{
    int euros = cents / 100;
    return euros * (100 - percent);
}

int main(void)
{
    printf("How many of each (1-9)? ");
    int c = getchar();
    printf("%c\n", c);
    if (c < '1' || c > '9') {
        printf("a digit from 1 to 9, please\n");
        return 1;
    }
    int qty = c - '0';

    int sum = subtotal(qty);
    printf("  subtotal         ");
    print_money(sum);
    printf("\n");
    int total = with_discount(sum, 10);
    printf("  total, 10%% off   ");
    print_money(total);
    printf("\n");
    return total;
}
