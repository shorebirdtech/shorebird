// Data-only padding in each data segment, sized by PAD, linked first so
// everything after it in those segments shifts by PAD bytes.
__attribute__((used, section("__TEXT,__pad"))) static const char text_pad[PAD] = {1};
__attribute__((used, section("__DATA_CONST,__pad"))) static const char const_pad[PAD] = {1};
__attribute__((used, section("__DATA,__pad"))) static char data_pad[PAD] = {1};
