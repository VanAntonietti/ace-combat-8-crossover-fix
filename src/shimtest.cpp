// Offline check: feed each original shader to Apple's converter directly (expected: SIGABRT
// on build 26581806+ or error 19 on build 25201480) and through the shim (expected: compiles).
// usage: shimtest <path/to/libmetalirconverter_real.dylib> <original_1.dxbc> [...]
#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>
#include <string>
#include <vector>

struct IRObject; struct IRCompiler; struct IRError;
extern "C" {
IRCompiler* IRCompilerCreate(void);
void IRCompilerDestroy(IRCompiler*);
unsigned IRErrorGetCode(const IRError*);
void IRErrorDestroy(IRError*);
void IRObjectDestroy(IRObject*);
}
IRObject* IRObjectCreateFromDXIL(const char*, unsigned long);
IRObject* IRCompilerAllocCompileAndLink(IRCompiler*, const std::vector<std::string>&, const IRObject*, IRError**);

static std::vector<char> slurp(const char* p) {
    FILE* f = fopen(p, "rb");
    if (!f) { perror(p); exit(2); }
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    std::vector<char> v(n);
    if (fread(v.data(), 1, n, f) != (size_t)n) exit(2);
    fclose(f);
    return v;
}

static unsigned compile(IRObject* in) {  // 0 = ok, otherwise the converter's error code
    IRCompiler* c = IRCompilerCreate();
    IRError* e = nullptr;
    std::vector<std::string> entry = {"TraceTilesClassifyCS"};
    IRObject* out = IRCompilerAllocCompileAndLink(c, entry, in, &e);
    unsigned code = 0;
    if (out) IRObjectDestroy(out);
    else { code = e ? IRErrorGetCode(e) : 9999; if (e) IRErrorDestroy(e); }
    IRCompilerDestroy(c);
    return code;
}

int main(int argc, char** argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: shimtest <libmetalirconverter_real.dylib> <original.dxbc> [...]\n");
        return 2;
    }
    void* h = dlopen(argv[1], RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen: %s\n", dlerror()); return 2; }
    auto real = (IRObject* (*)(const char*, unsigned long))dlsym(h, "_Z22IRObjectCreateFromDXILPKcm");

    int failed = 0;
    int total = argc - 2;
    for (int i = 2; i < argc; i++) {
        auto orig = slurp(argv[i]);
        if (total > 1) {
            printf("--- variant %d/%d (%s) ---\n", i - 1, total, argv[i]);
            fflush(stdout);
        }

        // Run direct test in a child process because build 26581806+ triggers SIGABRT in the stock converter.
        int direct_sig = 0;
        unsigned direct = 0;
        pid_t pid = fork();
        if (pid == 0) {
            int devnull = open("/dev/null", O_WRONLY);
            if (devnull >= 0) { dup2(devnull, 2); close(devnull); }
            _exit((int)compile(real(orig.data(), orig.size())));
        }
        int st = 0;
        waitpid(pid, &st, 0);
        if (WIFSIGNALED(st)) direct_sig = WTERMSIG(st);
        else if (WIFEXITED(st)) direct = (unsigned)WEXITSTATUS(st);

        unsigned shimmed = compile(IRObjectCreateFromDXIL(orig.data(), orig.size()));
        if (direct_sig)
            printf("original shader, Apple converter directly: CRASHED (signal %d)\n", direct_sig);
        else
            printf("original shader, Apple converter directly: %s (code %u)\n", direct ? "FAILED" : "compiled", direct);
        printf("original shader, through the shim:         %s (code %u)\n", shimmed ? "FAILED" : "compiled", shimmed);
        if (!direct_sig && direct == 0)
            printf("note: the stock converter now accepts this shader; you may not need the shim.\n");
        if (shimmed) failed = 1;
    }
    return failed;
}
