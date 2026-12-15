// Minimal native macOS (x86_64) wrapper around CrossOver's libdxcompiler.dylib.
// Disassembles DXBC/DXIL containers to LLVM IR text and reassembles patched IR back to DXBC.
//
// usage:
//   dxiltool dis  <libdxcompiler.dylib> <in.dxbc> <out.ll>
//   dxiltool asm  <libdxcompiler.dylib> <in.ll>   <out.dxbc>
//   dxiltool scan <libdxcompiler.dylib> <dir_of_dxbc>   (prints paths defining TraceTilesClassifyCS)
#include <algorithm>
#include <dirent.h>
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include <vector>

struct GUID { uint32_t d1; uint16_t d2, d3; uint8_t d4[8]; };
static const GUID CLSID_DxcLibrary   = {0x6245d6af, 0x66e0, 0x48fd, {0x80,0xb4,0x4d,0x27,0x17,0x96,0x74,0x8c}};
static const GUID IID_IDxcLibrary    = {0xe5204dc7, 0xd18c, 0x4c3c, {0xbd,0xfb,0x85,0x16,0x73,0x98,0x0f,0xe7}};
static const GUID CLSID_DxcCompiler  = {0x73e22d93, 0xe6ce, 0x47f3, {0xb5,0xbf,0xf0,0x66,0x4f,0x39,0xc1,0xb0}};
static const GUID IID_IDxcCompiler   = {0x8c210bf3, 0x011f, 0x4422, {0x8d,0x70,0x6f,0x9a,0xcb,0x8d,0xb6,0x17}};
static const GUID CLSID_DxcAssembler = {0xd728db68, 0xf903, 0x4f80, {0x94,0xcd,0xdc,0xcf,0x76,0xec,0x71,0x51}};
static const GUID IID_IDxcAssembler  = {0x091f7a26, 0x1c1f, 0x4948, {0x90,0x4b,0xe6,0xe3,0xa8,0xa7,0x71,0xd5}};

struct IUnknown {
    virtual int32_t QueryInterface(const GUID&, void**) = 0;
    virtual uint32_t AddRef() = 0;
    virtual uint32_t Release() = 0;
};
struct IDxcBlob : IUnknown {
    virtual void* GetBufferPointer() = 0;
    virtual size_t GetBufferSize() = 0;
};
struct IDxcBlobEncoding : IDxcBlob {
    virtual int32_t GetEncoding(int*, uint32_t*) = 0;
};
struct IDxcOperationResult : IUnknown {
    virtual int32_t GetStatus(int32_t*) = 0;
    virtual int32_t GetResult(IDxcBlob**) = 0;
    virtual int32_t GetErrorBuffer(IDxcBlobEncoding**) = 0;
};
struct IDxcLibrary : IUnknown {
    virtual int32_t SetMalloc(void*) = 0;
    virtual int32_t CreateBlobFromBlob(IDxcBlob*, uint32_t, uint32_t, IDxcBlob**) = 0;
    virtual int32_t CreateBlobFromFile(const void*, uint32_t*, IDxcBlobEncoding**) = 0;
    virtual int32_t CreateBlobWithEncodingFromPinned(const void*, uint32_t, uint32_t, IDxcBlobEncoding**) = 0;
    virtual int32_t CreateBlobWithEncodingOnHeapCopy(const void*, uint32_t, uint32_t, IDxcBlobEncoding**) = 0;
};
struct IDxcCompiler : IUnknown {
    virtual int32_t Compile(void*, void*, void*, void*, void*, uint32_t, void*, uint32_t, void*, void**) = 0;
    virtual int32_t Preprocess(void*, void*, void*, uint32_t, void*, uint32_t, void*, void**) = 0;
    virtual int32_t Disassemble(IDxcBlob*, IDxcBlobEncoding**) = 0;
};
struct IDxcAssembler : IUnknown {
    virtual int32_t AssembleToContainer(IDxcBlob*, IDxcOperationResult**) = 0;
};

typedef int32_t (*DxcCreateInstanceProc)(const GUID&, const GUID&, void**);

static std::vector<char> slurp(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f) { perror(path); exit(2); }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    std::vector<char> v(n > 0 ? (size_t)n : 0);
    if (n > 0 && fread(v.data(), 1, (size_t)n, f) != (size_t)n) { perror(path); exit(2); }
    fclose(f);
    return v;
}

int main(int argc, char** argv) {
    if (argc < 4) {
        fprintf(stderr, "usage: dxiltool dis|asm|scan <libdxcompiler.dylib> <in> [out]\n");
        return 2;
    }
    const char* mode = argv[1];
    void* h = dlopen(argv[2], RTLD_NOW);
    if (!h) { fprintf(stderr, "dlopen(%s): %s\n", argv[2], dlerror()); return 2; }
    auto create = (DxcCreateInstanceProc)dlsym(h, "DxcCreateInstance");
    if (!create) { fprintf(stderr, "dlsym DxcCreateInstance failed\n"); return 2; }

    IDxcLibrary* lib = nullptr;
    if (create(CLSID_DxcLibrary, IID_IDxcLibrary, (void**)&lib) < 0 || !lib) {
        fprintf(stderr, "failed to create IDxcLibrary\n");
        return 1;
    }

    if (strcmp(mode, "dis") == 0) {
        if (argc < 5) return 2;
        IDxcCompiler* comp = nullptr;
        if (create(CLSID_DxcCompiler, IID_IDxcCompiler, (void**)&comp) < 0 || !comp) return 1;
        auto data = slurp(argv[3]);
        IDxcBlobEncoding* blob = nullptr;
        if (lib->CreateBlobWithEncodingFromPinned(data.data(), (uint32_t)data.size(), 0, &blob) < 0) return 1;
        IDxcBlobEncoding* out = nullptr;
        int32_t hr = comp->Disassemble(blob, &out);
        blob->Release();
        if (hr < 0 || !out) { fprintf(stderr, "Disassemble failed (0x%x)\n", hr); return 1; }
        FILE* f = fopen(argv[4], "wb");
        if (!f) { perror(argv[4]); return 2; }
        fwrite(out->GetBufferPointer(), 1, out->GetBufferSize(), f);
        fclose(f);
        out->Release();
        return 0;
    }

    if (strcmp(mode, "asm") == 0) {
        if (argc < 5) return 2;
        IDxcAssembler* as = nullptr;
        if (create(CLSID_DxcAssembler, IID_IDxcAssembler, (void**)&as) < 0 || !as) return 1;
        auto data = slurp(argv[3]);
        IDxcBlobEncoding* blob = nullptr;
        if (lib->CreateBlobWithEncodingOnHeapCopy(data.data(), (uint32_t)data.size(), 65001, &blob) < 0) return 1;
        IDxcOperationResult* res = nullptr;
        int32_t hr = as->AssembleToContainer(blob, &res);
        blob->Release();
        if (hr < 0 || !res) { fprintf(stderr, "AssembleToContainer failed (0x%x)\n", hr); return 1; }
        int32_t status = -1;
        res->GetStatus(&status);
        if (status < 0) {
            IDxcBlobEncoding* err = nullptr;
            res->GetErrorBuffer(&err);
            if (err) {
                fprintf(stderr, "Assemble error:\n%.*s\n", (int)err->GetBufferSize(), (const char*)err->GetBufferPointer());
                err->Release();
            }
            res->Release();
            return 1;
        }
        IDxcBlob* out = nullptr;
        res->GetResult(&out);
        FILE* f = fopen(argv[4], "wb");
        if (!f) { perror(argv[4]); return 2; }
        fwrite(out->GetBufferPointer(), 1, out->GetBufferSize(), f);
        fclose(f);
        out->Release();
        res->Release();
        return 0;
    }

    if (strcmp(mode, "scan") == 0) {
        IDxcCompiler* comp = nullptr;
        if (create(CLSID_DxcCompiler, IID_IDxcCompiler, (void**)&comp) < 0 || !comp) return 1;
        DIR* d = opendir(argv[3]);
        if (!d) { perror(argv[3]); return 2; }
        std::vector<std::string> hits;
        struct dirent* ent;
        while ((ent = readdir(d)) != nullptr) {
            size_t len = strlen(ent->d_name);
            if (len < 6 || strcmp(ent->d_name + len - 5, ".dxbc") != 0) continue;
            std::string path = std::string(argv[3]) + "/" + ent->d_name;
            auto data = slurp(path.c_str());
            IDxcBlobEncoding* blob = nullptr;
            if (lib->CreateBlobWithEncodingFromPinned(data.data(), (uint32_t)data.size(), 0, &blob) < 0) continue;
            IDxcBlobEncoding* out = nullptr;
            if (comp->Disassemble(blob, &out) >= 0 && out) {
                const char* txt = (const char*)out->GetBufferPointer();
                size_t sz = out->GetBufferSize();
                if (memmem(txt, sz, "define void @TraceTilesClassifyCS()", 35) &&
                    memmem(txt, sz, "dx.op.waveActiveOp.i64", 22)) {
                    hits.push_back(path);
                }
                out->Release();
            }
            blob->Release();
        }
        closedir(d);
        std::sort(hits.begin(), hits.end());
        for (const auto& p : hits) printf("%s\n", p.c_str());
        return 0;
    }

    fprintf(stderr, "unknown mode: %s\n", mode);
    return 2;
}
