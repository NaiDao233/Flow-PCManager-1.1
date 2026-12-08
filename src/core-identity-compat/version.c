/* OFFLINE CANDIDATE identity-v3.3.0; not an installer or active migration.
 * Based on identity-v3.1 forwarding, model/OEM values and process-local IAT hooks.
 * Identity is initialized via REAL pointers BEFORE any hooks; no shared fallback.
 * No file/registry writes, environment/HKCU overrides, network or service calls.
 * Pure SHA256; identity initialization never calls LoadLibrary/CNG.
 * Existing bindings MUST be preserved/provisioned by the installer lead, not us.
 */
#include <windows.h>
#include <winver.h>
#include <psapi.h>
#include <winternl.h>
#include <stdint.h>
#include <string.h>
#include <wchar.h>
#include "identity_core.h"
#include "smbios_blob.h"
#define EXPORT /* export names/ordinals are explicitly listed in exports.def */
#define IDV33_BUILD "identity-v3.3.0-offline"

/* Exactly the inherited 17 version exports. Lazy SYSTEM32 forwarding is separate
 * from identity initialization. Pin the real DLL once loaded; no writable paths. */
static HMODULE g_realVersion;
static INIT_ONCE g_versionOnce=INIT_ONCE_STATIC_INIT;
static BOOL CALLBACK InitRealVersion(PINIT_ONCE once,PVOID param,PVOID *context) {
    (void)once;(void)param;(void)context;WCHAR path[MAX_PATH];
    UINT n=GetSystemDirectoryW(path,MAX_PATH);
    if(n&&n+13<MAX_PATH){memcpy(path+n,L"\\version.dll",13*sizeof(WCHAR));
        g_realVersion=LoadLibraryExW(path,NULL,LOAD_LIBRARY_SEARCH_SYSTEM32);}
    return TRUE; /* failed load stays failed, never search the application path */
}
static FARPROC RealVersionProc(const char *name) {
    InitOnceExecuteOnce(&g_versionOnce,InitRealVersion,NULL,NULL);
    if(!g_realVersion){SetLastError(ERROR_MOD_NOT_FOUND);return NULL;}
    FARPROC p=GetProcAddress(g_realVersion,name);if(!p)SetLastError(ERROR_PROC_NOT_FOUND);return p;
}
typedef BOOL (WINAPI *FN_GVI_A)(LPCSTR,DWORD,DWORD,LPVOID);
typedef BOOL (WINAPI *FN_GVI_W)(LPCWSTR,DWORD,DWORD,LPVOID);
typedef BOOL (WINAPI *FN_GVI_EXA)(DWORD,LPCSTR,DWORD,DWORD,LPVOID);
typedef BOOL (WINAPI *FN_GVI_EXW)(DWORD,LPCWSTR,DWORD,DWORD,LPVOID);
typedef BOOL (WINAPI *FN_GVI_BH)(DWORD,HANDLE,DWORD,LPVOID);
typedef DWORD (WINAPI *FN_GVIS_A)(LPCSTR,LPDWORD);
typedef DWORD (WINAPI *FN_GVIS_W)(LPCWSTR,LPDWORD);
typedef DWORD (WINAPI *FN_GVIS_EXA)(DWORD,LPCSTR,LPDWORD);
typedef DWORD (WINAPI *FN_GVIS_EXW)(DWORD,LPCWSTR,LPDWORD);
typedef DWORD (WINAPI *FN_VERFF_A)(DWORD,LPSTR,LPSTR,LPSTR,LPSTR,PUINT,LPSTR,PUINT);
typedef DWORD (WINAPI *FN_VERFF_W)(DWORD,LPWSTR,LPWSTR,LPWSTR,LPWSTR,PUINT,LPWSTR,PUINT);
typedef DWORD (WINAPI *FN_VERIF_A)(DWORD,LPSTR,LPSTR,LPSTR,LPSTR,LPSTR,LPSTR,PUINT);
typedef DWORD (WINAPI *FN_VERIF_W)(DWORD,LPWSTR,LPWSTR,LPWSTR,LPWSTR,LPWSTR,LPWSTR,PUINT);
typedef DWORD (WINAPI *FN_VLN_A)(DWORD,LPSTR,DWORD);
typedef DWORD (WINAPI *FN_VLN_W)(DWORD,LPWSTR,DWORD);
typedef BOOL (WINAPI *FN_VQV_A)(LPCVOID,LPCSTR,LPVOID*,PUINT);
typedef BOOL (WINAPI *FN_VQV_W)(LPCVOID,LPCWSTR,LPVOID*,PUINT);
EXPORT BOOL WINAPI GetFileVersionInfoA(LPCSTR f,DWORD h,DWORD n,LPVOID b){FN_GVI_A p=(FN_GVI_A)RealVersionProc("GetFileVersionInfoA");return p?p(f,h,n,b):FALSE;}
EXPORT BOOL WINAPI GetFileVersionInfoW(LPCWSTR f,DWORD h,DWORD n,LPVOID b){FN_GVI_W p=(FN_GVI_W)RealVersionProc("GetFileVersionInfoW");return p?p(f,h,n,b):FALSE;}
/* Undocumented export: preserve all four Win64 ABI arguments, including length. */
EXPORT BOOL WINAPI GetFileVersionInfoByHandle(DWORD f,HANDLE h,DWORD n,LPVOID b){FN_GVI_BH p=(FN_GVI_BH)RealVersionProc("GetFileVersionInfoByHandle");return p?p(f,h,n,b):FALSE;}
EXPORT BOOL WINAPI GetFileVersionInfoExA(DWORD x,LPCSTR f,DWORD h,DWORD n,LPVOID b){FN_GVI_EXA p=(FN_GVI_EXA)RealVersionProc("GetFileVersionInfoExA");return p?p(x,f,h,n,b):FALSE;}
EXPORT BOOL WINAPI GetFileVersionInfoExW(DWORD x,LPCWSTR f,DWORD h,DWORD n,LPVOID b){FN_GVI_EXW p=(FN_GVI_EXW)RealVersionProc("GetFileVersionInfoExW");return p?p(x,f,h,n,b):FALSE;}
EXPORT DWORD WINAPI GetFileVersionInfoSizeA(LPCSTR f,LPDWORD h){FN_GVIS_A p=(FN_GVIS_A)RealVersionProc("GetFileVersionInfoSizeA");return p?p(f,h):0;}
EXPORT DWORD WINAPI GetFileVersionInfoSizeW(LPCWSTR f,LPDWORD h){FN_GVIS_W p=(FN_GVIS_W)RealVersionProc("GetFileVersionInfoSizeW");return p?p(f,h):0;}
EXPORT DWORD WINAPI GetFileVersionInfoSizeExA(DWORD x,LPCSTR f,LPDWORD h){FN_GVIS_EXA p=(FN_GVIS_EXA)RealVersionProc("GetFileVersionInfoSizeExA");return p?p(x,f,h):0;}
EXPORT DWORD WINAPI GetFileVersionInfoSizeExW(DWORD x,LPCWSTR f,LPDWORD h){FN_GVIS_EXW p=(FN_GVIS_EXW)RealVersionProc("GetFileVersionInfoSizeExW");return p?p(x,f,h):0;}
EXPORT DWORD WINAPI VerFindFileA(DWORD f,LPSTR a,LPSTR b,LPSTR c,LPSTR d,PUINT e,LPSTR g,PUINT h){FN_VERFF_A p=(FN_VERFF_A)RealVersionProc("VerFindFileA");return p?p(f,a,b,c,d,e,g,h):ERROR_CALL_NOT_IMPLEMENTED;}
EXPORT DWORD WINAPI VerFindFileW(DWORD f,LPWSTR a,LPWSTR b,LPWSTR c,LPWSTR d,PUINT e,LPWSTR g,PUINT h){FN_VERFF_W p=(FN_VERFF_W)RealVersionProc("VerFindFileW");return p?p(f,a,b,c,d,e,g,h):ERROR_CALL_NOT_IMPLEMENTED;}
EXPORT DWORD WINAPI VerInstallFileA(DWORD f,LPSTR a,LPSTR b,LPSTR c,LPSTR d,LPSTR e,LPSTR g,PUINT h){FN_VERIF_A p=(FN_VERIF_A)RealVersionProc("VerInstallFileA");return p?p(f,a,b,c,d,e,g,h):ERROR_CALL_NOT_IMPLEMENTED;}
EXPORT DWORD WINAPI VerInstallFileW(DWORD f,LPWSTR a,LPWSTR b,LPWSTR c,LPWSTR d,LPWSTR e,LPWSTR g,PUINT h){FN_VERIF_W p=(FN_VERIF_W)RealVersionProc("VerInstallFileW");return p?p(f,a,b,c,d,e,g,h):ERROR_CALL_NOT_IMPLEMENTED;}
EXPORT DWORD WINAPI VerLanguageNameA(DWORD x,LPSTR b,DWORD n){FN_VLN_A p=(FN_VLN_A)RealVersionProc("VerLanguageNameA");return p?p(x,b,n):0;}
EXPORT DWORD WINAPI VerLanguageNameW(DWORD x,LPWSTR b,DWORD n){FN_VLN_W p=(FN_VLN_W)RealVersionProc("VerLanguageNameW");return p?p(x,b,n):0;}
EXPORT BOOL WINAPI VerQueryValueA(LPCVOID a,LPCSTR b,LPVOID*c,PUINT d){FN_VQV_A p=(FN_VQV_A)RealVersionProc("VerQueryValueA");return p?p(a,b,c,d):FALSE;}
EXPORT BOOL WINAPI VerQueryValueW(LPCVOID a,LPCWSTR b,LPVOID*c,PUINT d){FN_VQV_W p=(FN_VQV_W)RealVersionProc("VerQueryValueW");return p?p(a,b,c,d):FALSE;}

/* Real implementations: kernelbase instead of advapi32 import thunks (v3.1
 * recursion fix). Direct imports below are NOT among the patched APIs. */
typedef UINT (WINAPI *FN_GSFT)(DWORD,DWORD,PVOID,DWORD);
typedef UINT (WINAPI *FN_ESFT)(DWORD,PVOID,DWORD);
typedef LONG (WINAPI *FN_RQVW)(HKEY,LPCWSTR,LPDWORD,LPDWORD,LPBYTE,LPDWORD);
typedef LONG (WINAPI *FN_RQVA)(HKEY,LPCSTR,LPDWORD,LPDWORD,LPBYTE,LPDWORD);
typedef LONG (WINAPI *FN_RGVW)(HKEY,LPCWSTR,LPCWSTR,DWORD,LPDWORD,PVOID,LPDWORD);
typedef LONG (WINAPI *FN_RGVA)(HKEY,LPCSTR,LPCSTR,DWORD,LPDWORD,PVOID,LPDWORD);
typedef LONG (NTAPI *FN_NTQKEY)(HANDLE,ULONG,PVOID,ULONG,PULONG);
typedef FARPROC (WINAPI *FN_GPA)(HMODULE,LPCSTR);
static FN_GSFT g_realGSFT;static FN_ESFT g_realESFT;
static FN_RQVW g_realRQVW;static FN_RQVA g_realRQVA;
static FN_RGVW g_realRGVW;static FN_RGVA g_realRGVA;
static FN_NTQKEY g_ntQueryKey;static FN_GPA g_realGPA;
static BOOL g_realReady,g_identityReady;
static DEVICE_ID g_identity;
static WCHAR g_serialW[17],g_uuidW[37];
static BYTE g_smbios[16384];static DWORD g_smbiosSize;
static unsigned g_identitySource; /* 1 SMBIOS, 2 MachineGuid, 3 protected override */
static void ResolveRealProcs(void){
    HMODULE kb=GetModuleHandleW(L"kernelbase.dll"),k32=GetModuleHandleW(L"kernel32.dll"),nt=GetModuleHandleW(L"ntdll.dll");
    if(kb){
        g_realGSFT=(FN_GSFT)GetProcAddress(kb,"GetSystemFirmwareTable");g_realESFT=(FN_ESFT)GetProcAddress(kb,"EnumSystemFirmwareTables");
        g_realRQVW=(FN_RQVW)GetProcAddress(kb,"RegQueryValueExW");g_realRQVA=(FN_RQVA)GetProcAddress(kb,"RegQueryValueExA");
        g_realRGVW=(FN_RGVW)GetProcAddress(kb,"RegGetValueW");g_realRGVA=(FN_RGVA)GetProcAddress(kb,"RegGetValueA");
    }
    if(k32)g_realGPA=(FN_GPA)GetProcAddress(k32,"GetProcAddress");
    if(nt)g_ntQueryKey=(FN_NTQKEY)GetProcAddress(nt,"NtQueryKey");
    g_realReady=g_realGSFT&&g_realESFT&&g_realRQVW&&g_realRQVA&&g_realRGVW&&g_realRGVA&&g_realGPA&&g_ntQueryKey;
}

/* Read-only protected machine override. Absence -> derive; PRESENT but invalid,
 * inaccessible or insecure -> FAIL CLOSED, never silently discard a binding.
 * Only SYSTEM / Administrators / TrustedInstaller may own or have write ACEs.
 * Each ancestor is checked as well; leaf must have a protected, non-NULL DACL.
 * This deliberately rejects exotic ACLs rather than interpreting them loosely. */
static int TrustedSid(PSID sid){
    static const BYTE ntAuthority[6]={0,0,0,0,0,5};
    if(!sid||!IsValidSid(sid)||memcmp(GetSidIdentifierAuthority(sid)->Value,ntAuthority,6))return 0;
    BYTE n=*GetSidSubAuthorityCount(sid);if(!n)return 0;DWORD a=*GetSidSubAuthority(sid,0);
    if(n==1&&a==SECURITY_LOCAL_SYSTEM_RID)return 1;
    if(n==2&&a==SECURITY_BUILTIN_DOMAIN_RID&&*GetSidSubAuthority(sid,1)==DOMAIN_ALIAS_RID_ADMINS)return 1;
    static const DWORD ti[6]={80,956008885,3418522649u,1831038044,1853292631,2271478464u};
    if(n!=6)return 0;for(unsigned i=0;i<6;i++)if(*GetSidSubAuthority(sid,i)!=ti[i])return 0;return 1;
}
static int ProtectedDescriptor(PSECURITY_DESCRIPTOR sd,int leaf){
    SECURITY_DESCRIPTOR_CONTROL control;DWORD rev;PSID owner=NULL;BOOL ownerDefaulted,present,defaulted;PACL acl=NULL;
    if(!IsValidSecurityDescriptor(sd)||!GetSecurityDescriptorControl(sd,&control,&rev)||
       (leaf&&!(control&SE_DACL_PROTECTED))||!GetSecurityDescriptorOwner(sd,&owner,&ownerDefaulted)||!TrustedSid(owner)||
       !GetSecurityDescriptorDacl(sd,&present,&acl,&defaulted)||!present||!acl||!IsValidAcl(acl))return 0;
    for(DWORD i=0;i<acl->AceCount;i++){
        ACE_HEADER *head=NULL;if(!GetAce(acl,i,(LPVOID*)&head)||!head||head->AceSize<sizeof(ACE_HEADER))return 0;
        if(head->AceType==ACCESS_DENIED_ACE_TYPE)continue;
        if(head->AceType!=ACCESS_ALLOWED_ACE_TYPE||head->AceSize<sizeof(ACCESS_ALLOWED_ACE))return 0;
        ACCESS_ALLOWED_ACE *ace=(ACCESS_ALLOWED_ACE*)head;
        PSID sid=(PSID)&ace->SidStart;DWORD sidRoom=head->AceSize-FIELD_OFFSET(ACCESS_ALLOWED_ACE,SidStart);
        if(sidRoom<8||((SID*)sid)->SubAuthorityCount>(sidRoom-8)/sizeof(DWORD)||!IsValidSid(sid)||GetLengthSid(sid)>sidRoom)return 0;
        ACCESS_MASK writes=KEY_SET_VALUE|KEY_CREATE_SUB_KEY|KEY_CREATE_LINK|DELETE|WRITE_DAC|WRITE_OWNER|GENERIC_WRITE|GENERIC_ALL|MAXIMUM_ALLOWED;
        if((ace->Mask&writes)&&!TrustedSid(sid))return 0;
    }
    return 1;
}
static int ProtectedKey(HKEY key,int leaf){
    BYTE buf[8192];DWORD n=sizeof(buf);
    if(RegGetKeySecurity(key,OWNER_SECURITY_INFORMATION|DACL_SECURITY_INFORMATION,(PSECURITY_DESCRIPTOR)buf,&n)!=ERROR_SUCCESS)return 0;
    return ProtectedDescriptor((PSECURITY_DESCRIPTOR)buf,leaf);
}
static int ReadExactWide(HKEY key,LPCWSTR name,char *out,DWORD chars){
    WCHAR buf[64];DWORD bytes=sizeof(buf),type=0;
    if(chars+1>64||g_realRQVW(key,name,NULL,&type,(LPBYTE)buf,&bytes)!=ERROR_SUCCESS||type!=REG_SZ||bytes!=(chars+1)*sizeof(WCHAR)||buf[chars]!=0)return 0;
    for(DWORD i=0;i<chars;i++){if(!buf[i]||buf[i]>127)return 0;out[i]=(char)buf[i];}out[chars]=0;return 1;
}
static int ReadOverride(DEVICE_ID *out){
    HKEY key=NULL;LONG st=RegOpenKeyExW(HKEY_LOCAL_MACHINE,L"SOFTWARE\\HwPcMod\\DeviceIdentity",0,KEY_QUERY_VALUE|READ_CONTROL|KEY_WOW64_64KEY,&key);
    if(st==ERROR_FILE_NOT_FOUND||st==ERROR_PATH_NOT_FOUND)return 0;
    if(st!=ERROR_SUCCESS)return -1;
    int result=-1;HKEY parent=NULL;FILETIME before,after;DWORD version=0,bytes=sizeof(version),type=0;char serial[17],uuid[37];
    if(!ProtectedKey(key,1))goto done;
    const WCHAR *parents[]={L"SOFTWARE",L"SOFTWARE\\HwPcMod"};
    for(unsigned i=0;i<2;i++){
        if(RegOpenKeyExW(HKEY_LOCAL_MACHINE,parents[i],0,READ_CONTROL|KEY_WOW64_64KEY,&parent)!=ERROR_SUCCESS)goto done;
        int secure=ProtectedKey(parent,0);RegCloseKey(parent);parent=NULL;if(!secure)goto done;
    }
    if(RegQueryInfoKeyW(key,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,&before)!=ERROR_SUCCESS)goto done;
    if(g_realRQVW(key,L"Version",NULL,&type,(LPBYTE)&version,&bytes)!=ERROR_SUCCESS||type!=REG_DWORD||bytes!=4||version!=1||
       !ReadExactWide(key,L"SerialNumber",serial,16)||!ReadExactWide(key,L"UUID",uuid,36))goto done;
    if(RegQueryInfoKeyW(key,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,NULL,&after)!=ERROR_SUCCESS||memcmp(&before,&after,sizeof(before)))goto done;
    if(id_override_parse(version,serial,16,uuid,36,out))result=1;
 done:RegCloseKey(key);return result;
}
/* SMBIOS read failures/malformed tables are NOT interpreted as a different
 * machine source. Fallback occurs only on clean unavailability/no usable UUID. */
static int ReadSmbiosSeed(uint8_t seed[16]){
    SetLastError(ERROR_SUCCESS);UINT n=g_realGSFT(0x52534d42u,0,NULL,0);
    if(!n){DWORD e=GetLastError();return (e==ERROR_INVALID_FUNCTION||e==ERROR_NOT_SUPPORTED||e==ERROR_FILE_NOT_FOUND)?0:-1;}
    if(n<8||n>ID_MAX_RSMB)return -1;
    BYTE *raw=(BYTE*)HeapAlloc(GetProcessHeap(),0,n);if(!raw)return -1;
    UINT got=g_realGSFT(0x52534d42u,0,raw,n);int result=got==n?id_actual_uuid(raw,n,seed):-1;
    SecureZeroMemory(raw,n);HeapFree(GetProcessHeap(),0,raw);return result;
}
static int ReadMachineGuidSeed(uint8_t seed[16]){
    HKEY key=NULL;WCHAR buf[64];char ascii[37];DWORD bytes=sizeof(buf),type=0;
    if(RegOpenKeyExW(HKEY_LOCAL_MACHINE,L"SOFTWARE\\Microsoft\\Cryptography",0,KEY_QUERY_VALUE|KEY_WOW64_64KEY,&key)!=ERROR_SUCCESS)return 0;
    LONG st=g_realRQVW(key,L"MachineGuid",NULL,&type,(LPBYTE)buf,&bytes);RegCloseKey(key);
    if(st!=ERROR_SUCCESS||type!=REG_SZ||bytes!=37*sizeof(WCHAR)||buf[36])return 0;
    for(unsigned i=0;i<36;i++){if(!buf[i]||buf[i]>127)return 0;ascii[i]=(char)buf[i];}ascii[36]=0;
    return id_uuid_parse(ascii,36,seed,0);
}
static int PublishIdentity(const DEVICE_ID *id,unsigned source){
    DWORD bytes=(DWORD)id_build_smbios(g_vghh_template,VGHH_TEMPLATE_SIZE,id,g_smbios,sizeof(g_smbios));
    if(!bytes)return 0;
    g_identity=*id;g_smbiosSize=bytes;g_identitySource=source;
    for(unsigned i=0;i<17;i++)g_serialW[i]=(WCHAR)(unsigned char)id->serial[i];
    for(unsigned i=0;i<37;i++)g_uuidW[i]=(WCHAR)(unsigned char)id->uuid_text[i];
    g_identityReady=TRUE;return 1;
}
static int InitializeIdentity(void){
    DEVICE_ID id;uint8_t seed[16];int override=ReadOverride(&id);unsigned source=3;
    if(override<0)return 0;
    if(!override){int sm=ReadSmbiosSeed(seed);if(sm<0)return 0;source=sm?1:2;
        if(!sm&&!ReadMachineGuidSeed(seed))return 0;
        if(!id_derive(source,seed,&id)){SecureZeroMemory(seed,sizeof(seed));return 0;}
        SecureZeroMemory(seed,sizeof(seed));}
    return PublishIdentity(&id,source);
}

/* Registry values preserve v3.1 model/BIOS/CN-OEM data; all serial aliases and
 * SystemUUID use the single immutable machine identity. UUID text is canonical
 * uppercase with SMBIOS mixed-endian bytes converted by identity_core.h. */
#define KEYBIOS 1u
#define KEYSYS 2u
#define KEYSI 4u
typedef struct {const WCHAR *name,*str;DWORD dword,type;unsigned keys;} ID_VALUE;
static const ID_VALUE g_values[]={
 {L"SystemManufacturer",L"HUAWEI",0,REG_SZ,KEYBIOS|KEYSI},
 {L"SystemProductName",L"VGHH-XX",0,REG_SZ,KEYBIOS|KEYSI},
 {L"SystemVersion",L"M1010",0,REG_SZ,KEYBIOS},
 {L"SystemFamily",L"MateBook X",0,REG_SZ,KEYBIOS},
 {L"SystemSKU",L"C233",0,REG_SZ,KEYBIOS},
 {L"BaseBoardManufacturer",L"HUAWEI",0,REG_SZ,KEYBIOS},
 {L"BaseBoardProduct",L"VGHH-XX-PCB",0,REG_SZ,KEYBIOS},
 {L"BaseBoardVersion",L"M1010",0,REG_SZ,KEYBIOS},
 {L"BaseBoardSerialNumber",g_serialW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"BIOSSerialNumber",g_serialW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"SystemSerialNumber",g_serialW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"SerialNumber",g_serialW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"ChassisSerialNumber",g_serialW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"SystemUUID",g_uuidW,0,REG_SZ,KEYBIOS|KEYSI},
 {L"BIOSVendor",L"HUAWEI",0,REG_SZ,KEYBIOS|KEYSI},
 {L"BIOSVersion",L"1.18",0,REG_SZ,KEYBIOS|KEYSI},
 {L"BIOSReleaseDate",L"06/11/2024",0,REG_SZ,KEYBIOS|KEYSI},
 {L"BiosMajorRelease",NULL,1,REG_DWORD,KEYBIOS},
 {L"BiosMinorRelease",NULL,18,REG_DWORD,KEYBIOS},
 {L"ECFirmwareMajorRelease",NULL,1,REG_DWORD,KEYBIOS},
 {L"ECFirmwareMinorRelease",NULL,18,REG_DWORD,KEYBIOS},
 {L"EnclosureType",NULL,10,REG_DWORD,KEYBIOS},
 {L"SystemBiosVersion",L"1.18",0,REG_MULTI_SZ,KEYSYS}
};
#define VALUE_COUNT (sizeof(g_values)/sizeof(g_values[0]))
static unsigned ClassifyKeyPath(const WCHAR *path){
    static const WCHAR root[]=L"\\REGISTRY\\MACHINE\\";
    if(!path||_wcsnicmp(path,root,(sizeof(root)/sizeof(root[0]))-1))return 0;
    const WCHAR *p=path+(sizeof(root)/sizeof(root[0]))-1;
    if(!_wcsicmp(p,L"HARDWARE\\DESCRIPTION\\System\\BIOS"))return KEYBIOS;
    if(!_wcsicmp(p,L"HARDWARE\\DESCRIPTION\\System"))return KEYSYS;
    if(!_wcsnicmp(p,L"SYSTEM\\",7)){
        p+=7;
        if(!_wcsnicmp(p,L"CurrentControlSet\\",18))p+=18;
        else if(!_wcsnicmp(p,L"ControlSet",10)&&p[10]>='0'&&p[10]<='9'&&p[11]>='0'&&p[11]<='9'&&p[12]>='0'&&p[12]<='9'&&p[13]=='\\')p+=14;
        else return 0;
        if(!_wcsicmp(p,L"Control\\SystemInformation"))return KEYSI;
    }return 0;
}
static unsigned ClassifyKeyHandle(HKEY key){
    union {ULONG align;BYTE b[4096];} info;ULONG got=0;
    if(!g_ntQueryKey||!key)return 0;
    if(g_ntQueryKey(key,3,info.b,sizeof(info.b)-sizeof(WCHAR),&got)!=0)return 0;
    ULONG bytes;memcpy(&bytes,info.b,4);
    if(bytes<2||bytes%2||bytes>sizeof(info.b)-6)return 0;
    WCHAR *name=(WCHAR*)(info.b+4);name[bytes/2]=0;return ClassifyKeyPath(name);
}
/* Resolve root handle + optional RELATIVE subkey. Never spoof HKCU or suffix-
 * matched application keys; no opening of new keys from a hook body. */
static unsigned ClassifySubKey(HKEY key,LPCWSTR sub){
    if(!sub||!sub[0])return ClassifyKeyHandle(key);
    WCHAR full[2048];size_t n=wcslen(sub);
    if(key==HKEY_LOCAL_MACHINE){static const WCHAR root[]=L"\\REGISTRY\\MACHINE\\";
        size_t r=(sizeof(root)/sizeof(root[0]))-1;if(n+r>=2048)return 0;memcpy(full,root,r*sizeof(WCHAR));memcpy(full+r,sub,(n+1)*sizeof(WCHAR));return ClassifyKeyPath(full);}
    union {ULONG align;BYTE b[4096];} info;ULONG got=0,bytes;
    if(!g_ntQueryKey||g_ntQueryKey(key,3,info.b,sizeof(info.b)-sizeof(WCHAR),&got)!=0)return 0;
    memcpy(&bytes,info.b,4);if(bytes%2||bytes>sizeof(info.b)-6)return 0;
    size_t k=bytes/2;if(k+n+1>=2048)return 0;memcpy(full,info.b+4,bytes);full[k++]='\\';memcpy(full+k,sub,(n+1)*sizeof(WCHAR));return ClassifyKeyPath(full);
}
static const ID_VALUE *FindValueByName(LPCWSTR name,unsigned cls){
    if(!g_identityReady||!name||!cls)return NULL;
    for(size_t i=0;i<VALUE_COUNT;i++)if((g_values[i].keys&cls)&&!_wcsicmp(name,g_values[i].name))return &g_values[i];return NULL;
}
static LONG SpoofQuery(const ID_VALUE *v,LPDWORD type,PVOID data,LPDWORD cb,int ansi){
    if(data&&!cb)return ERROR_INVALID_PARAMETER;
    DWORD bytes=v->type==REG_DWORD?4:(DWORD)((wcslen(v->str)+(v->type==REG_MULTI_SZ?2:1))*(ansi?1:sizeof(WCHAR)));
    if(type)*type=v->type;
    if(!data){if(cb)*cb=bytes;return ERROR_SUCCESS;}
    if(*cb<bytes){*cb=bytes;return ERROR_MORE_DATA;}
    if(v->type==REG_DWORD)memcpy(data,&v->dword,4);
    else {size_t n=wcslen(v->str);memset(data,0,bytes);
        if(ansi){for(size_t i=0;i<n;i++)((BYTE*)data)[i]=(BYTE)v->str[i];}
        else memcpy(data,v->str,n*sizeof(WCHAR));}
    *cb=bytes;return ERROR_SUCCESS;
}
static LONG SpoofQueryW(const ID_VALUE*v,LPDWORD t,LPBYTE d,LPDWORD c){return SpoofQuery(v,t,d,c,0);}
static LONG SpoofQueryA(const ID_VALUE*v,LPDWORD t,LPBYTE d,LPDWORD c){return SpoofQuery(v,t,d,c,1);}
static BOOL TypeAccepted(DWORD flags,DWORD type){DWORD m=flags&0xffff;
    return !m||(type==REG_SZ&&(m&RRF_RT_REG_SZ))||(type==REG_MULTI_SZ&&(m&RRF_RT_REG_MULTI_SZ))||(type==REG_DWORD&&(m&RRF_RT_REG_DWORD));}
static LONG SpoofGet(const ID_VALUE*v,DWORD flags,LPDWORD t,PVOID d,LPDWORD c,int ansi){
    DWORD capacity=c?*c:0;LONG st;
    if((d&&!c)||((flags&RRF_SUBKEY_WOW6464KEY)&&(flags&RRF_SUBKEY_WOW6432KEY)))st=ERROR_INVALID_PARAMETER;
    else if(!TypeAccepted(flags,v->type)){if(t)*t=v->type;if(c)*c=v->type==REG_DWORD?4:(DWORD)((wcslen(v->str)+(v->type==REG_MULTI_SZ?2:1))*(ansi?1:2));st=ERROR_UNSUPPORTED_TYPE;}
    else st=SpoofQuery(v,t,d,c,ansi);
    if(st!=ERROR_SUCCESS&&(flags&RRF_ZEROONFAILURE)&&d&&c)memset(d,0,capacity);return st;
}
static DWORD g_tlsGuard=TLS_OUT_OF_INDEXES;
static int HookEnter(void){DWORD error=GetLastError();int entered=0;if(g_tlsGuard!=TLS_OUT_OF_INDEXES&&!TlsGetValue(g_tlsGuard))entered=TlsSetValue(g_tlsGuard,(LPVOID)1)!=0;SetLastError(error);return entered;}
static void HookLeave(void){DWORD error=GetLastError();if(g_tlsGuard!=TLS_OUT_OF_INDEXES)TlsSetValue(g_tlsGuard,NULL);SetLastError(error);}
static UINT WINAPI HookGSFT(DWORD sig,DWORD id,PVOID buf,DWORD size){
    if(!g_identityReady||!HookEnter())return g_realGSFT?g_realGSFT(sig,id,buf,size):0;
    UINT ret;if(sig==0x52534d42u&&id==0){ret=g_smbiosSize;if(buf&&size>=ret)memcpy(buf,g_smbios,ret);}
    else ret=g_realGSFT?g_realGSFT(sig,id,buf,size):0;HookLeave();return ret;
}
static UINT WINAPI HookESFT(DWORD sig,PVOID buf,DWORD size){
    if(!g_identityReady||!HookEnter())return g_realESFT?g_realESFT(sig,buf,size):0;
    UINT ret;if(sig==0x52534d42u){ret=4;if(buf&&size>=4)memset(buf,0,4);}
    else ret=g_realESFT?g_realESFT(sig,buf,size):0;HookLeave();return ret;
}
static LONG WINAPI HookRQVW(HKEY k,LPCWSTR n,LPDWORD r,LPDWORD t,LPBYTE d,LPDWORD c){
    if(!g_identityReady||!HookEnter())return g_realRQVW?g_realRQVW(k,n,r,t,d,c):ERROR_PROC_NOT_FOUND;
    const ID_VALUE*v=FindValueByName(n,ClassifyKeyHandle(k));LONG st=v?(r?ERROR_INVALID_PARAMETER:SpoofQueryW(v,t,d,c)):(g_realRQVW?g_realRQVW(k,n,r,t,d,c):ERROR_PROC_NOT_FOUND);HookLeave();return st;
}
static LONG WINAPI HookRQVA(HKEY k,LPCSTR n,LPDWORD r,LPDWORD t,LPBYTE d,LPDWORD c){
    if(!g_identityReady||!HookEnter())return g_realRQVA?g_realRQVA(k,n,r,t,d,c):ERROR_PROC_NOT_FOUND;
    WCHAR w[128];const ID_VALUE*v=NULL;if(n&&MultiByteToWideChar(CP_ACP,0,n,-1,w,128)>0)v=FindValueByName(w,ClassifyKeyHandle(k));
    LONG st=v?(r?ERROR_INVALID_PARAMETER:SpoofQueryA(v,t,d,c)):(g_realRQVA?g_realRQVA(k,n,r,t,d,c):ERROR_PROC_NOT_FOUND);HookLeave();return st;
}
static LONG WINAPI HookRGVW(HKEY k,LPCWSTR s,LPCWSTR n,DWORD f,LPDWORD t,PVOID d,LPDWORD c){
    if(!g_identityReady||!HookEnter())return g_realRGVW?g_realRGVW(k,s,n,f,t,d,c):ERROR_PROC_NOT_FOUND;
    const ID_VALUE*v=FindValueByName(n,ClassifySubKey(k,s));LONG st=v?SpoofGet(v,f,t,d,c,0):(g_realRGVW?g_realRGVW(k,s,n,f,t,d,c):ERROR_PROC_NOT_FOUND);HookLeave();return st;
}
static LONG WINAPI HookRGVA(HKEY k,LPCSTR s,LPCSTR n,DWORD f,LPDWORD t,PVOID d,LPDWORD c){
    if(!g_identityReady||!HookEnter())return g_realRGVA?g_realRGVA(k,s,n,f,t,d,c):ERROR_PROC_NOT_FOUND;
    WCHAR wn[128],ws[2048];const ID_VALUE*v=NULL;
    if(n&&MultiByteToWideChar(CP_ACP,0,n,-1,wn,128)>0&&(!s||MultiByteToWideChar(CP_ACP,0,s,-1,ws,2048)>0))v=FindValueByName(wn,ClassifySubKey(k,s?ws:NULL));
    LONG st=v?SpoofGet(v,f,t,d,c,1):(g_realRGVA?g_realRGVA(k,s,n,f,t,d,c):ERROR_PROC_NOT_FOUND);HookLeave();return st;
}
static FARPROC WINAPI HookGPA(HMODULE m,LPCSTR n){
    if(!g_realGPA)return NULL;FARPROC real=g_realGPA(m,n);
    if(!g_identityReady||!n||((ULONG_PTR)n>>16)==0||!HookEnter())return real;
    FARPROC ret=real;
    /* Do not hijack a same-named export from an unrelated DLL. */
    if(!strcmp(n,"GetSystemFirmwareTable")&&real==(FARPROC)g_realGSFT)ret=(FARPROC)HookGSFT;
    else if(!strcmp(n,"EnumSystemFirmwareTables")&&real==(FARPROC)g_realESFT)ret=(FARPROC)HookESFT;
    else if(!strcmp(n,"RegQueryValueExW")&&real==(FARPROC)g_realRQVW)ret=(FARPROC)HookRQVW;
    else if(!strcmp(n,"RegQueryValueExA")&&real==(FARPROC)g_realRQVA)ret=(FARPROC)HookRQVA;
    else if(!strcmp(n,"RegGetValueW")&&real==(FARPROC)g_realRGVW)ret=(FARPROC)HookRGVW;
    else if(!strcmp(n,"RegGetValueA")&&real==(FARPROC)g_realRGVA)ret=(FARPROC)HookRGVA;
    HookLeave();return ret;
}

/* Process-local IAT patching inherited in shape from v3.1. Exclude self, real
 * version.dll and ALL System32 modules (especially advapi32's import thunk).
 * Validate PE RVAs before walking. No remote handles/injection/rescan thread. */
static HMODULE g_selfModule;static WCHAR g_systemDir[MAX_PATH];static size_t g_systemDirLen;
static int InImage(DWORD rva,size_t size,DWORD image){return rva&&rva<image&&size<=image-rva;}
static int ImageString(BYTE*base,DWORD rva,DWORD image){if(!InImage(rva,1,image))return 0;return memchr(base+rva,0,image-rva)!=NULL;}
static BOOL IsDeniedModule(HMODULE m){
    if(!m||m==g_selfModule||m==g_realVersion)return TRUE;
    WCHAR path[2048];DWORD n=GetModuleFileNameW(m,path,2048);if(!n||n>=2048)return TRUE;
    if(g_systemDirLen&&n>g_systemDirLen&&!_wcsnicmp(path,g_systemDir,g_systemDirLen)&&path[g_systemDirLen]=='\\')return TRUE;
    const WCHAR*b=wcsrchr(path,'\\');b=b?b+1:path;
    return !_wcsicmp(b,L"version.dll")||!_wcsnicmp(b,L"api-ms-win-",11);
}
static const char*const g_hookNames[]={"GetSystemFirmwareTable","EnumSystemFirmwareTables","RegQueryValueExW","RegQueryValueExA","RegGetValueW","RegGetValueA","GetProcAddress"};
static void*const g_hookAddrs[]={(void*)HookGSFT,(void*)HookESFT,(void*)HookRQVW,(void*)HookRQVA,(void*)HookRGVW,(void*)HookRGVA,(void*)HookGPA};
static void PatchModuleIAT(HMODULE m){
    if(!g_identityReady||IsDeniedModule(m))return;BYTE*base=(BYTE*)m;
    IMAGE_DOS_HEADER*dos=(IMAGE_DOS_HEADER*)base;
    if(dos->e_magic!=IMAGE_DOS_SIGNATURE||dos->e_lfanew<=0||dos->e_lfanew>0x100000)return;
    IMAGE_NT_HEADERS*nt=(IMAGE_NT_HEADERS*)(base+dos->e_lfanew);
    if(nt->Signature!=IMAGE_NT_SIGNATURE||nt->OptionalHeader.Magic!=IMAGE_NT_OPTIONAL_HDR64_MAGIC)return;
    DWORD image=nt->OptionalHeader.SizeOfImage;
    if(nt->OptionalHeader.NumberOfRvaAndSizes<=IMAGE_DIRECTORY_ENTRY_IMPORT)return;
    IMAGE_DATA_DIRECTORY dd=nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
    if(!InImage(dd.VirtualAddress,dd.Size,image)||dd.Size<sizeof(IMAGE_IMPORT_DESCRIPTOR))return;
    for(DWORD offset=0;offset+sizeof(IMAGE_IMPORT_DESCRIPTOR)<=dd.Size;offset+=sizeof(IMAGE_IMPORT_DESCRIPTOR)){
        IMAGE_IMPORT_DESCRIPTOR*imp=(IMAGE_IMPORT_DESCRIPTOR*)(base+dd.VirtualAddress+offset);if(!imp->Name)break;
        if(!ImageString(base,imp->Name,image)||!imp->OriginalFirstThunk||!imp->FirstThunk)continue;
        const char*lib=(const char*)(base+imp->Name);
        if(_stricmp(lib,"kernel32.dll")&&_stricmp(lib,"kernelbase.dll")&&_stricmp(lib,"advapi32.dll")&&_strnicmp(lib,"api-ms-win-core-",16))continue;
        for(size_t i=0;;i++){
            size_t delta=i*sizeof(IMAGE_THUNK_DATA);
            if(delta>image||!InImage(imp->OriginalFirstThunk,delta+sizeof(IMAGE_THUNK_DATA),image)||!InImage(imp->FirstThunk,delta+sizeof(IMAGE_THUNK_DATA),image))break;
            IMAGE_THUNK_DATA*thunk=(IMAGE_THUNK_DATA*)(base+imp->OriginalFirstThunk+delta);
            IMAGE_THUNK_DATA*iat=(IMAGE_THUNK_DATA*)(base+imp->FirstThunk+delta);if(!thunk->u1.Function)break;
            if(IMAGE_SNAP_BY_ORDINAL(thunk->u1.Ordinal)||thunk->u1.AddressOfData>0xffffffffu)continue;
            DWORD rva=(DWORD)thunk->u1.AddressOfData;
            if(!InImage(rva,sizeof(WORD)+2,image)||!ImageString(base,rva+sizeof(WORD),image))continue;
            const char*name=(const char*)(base+rva+sizeof(WORD));
            for(unsigned k=0;k<7;k++)if(!strcmp(name,g_hookNames[k])){
                if((void*)iat->u1.Function!=g_hookAddrs[k]){DWORD old;
                    if(VirtualProtect(&iat->u1.Function,sizeof(void*),PAGE_READWRITE,&old)){
                        InterlockedExchangePointer((PVOID volatile*)&iat->u1.Function,g_hookAddrs[k]);DWORD unused;VirtualProtect(&iat->u1.Function,sizeof(void*),old,&unused);}}
                break;
            }
        }
    }
}
static void PatchAllModules(void){HMODULE mods[1024];DWORD needed=0;
    if(EnumProcessModules(GetCurrentProcess(),mods,sizeof(mods),&needed)){DWORD count=needed/sizeof(HMODULE);if(count>1024)count=1024;for(DWORD i=0;i<count;i++)PatchModuleIAT(mods[i]);}}
typedef struct {ULONG Flags;const UNICODE_STRING*FullDllName,*BaseDllName;PVOID DllBase;ULONG SizeOfImage;} ID_LDR_LOADED;
typedef union {ULONG Flags;ID_LDR_LOADED Loaded,Unloaded;} ID_LDR_DATA;
typedef VOID (NTAPI *FN_NOTIFICATION)(ULONG,const ID_LDR_DATA*,PVOID);
typedef LONG (NTAPI *FN_LDRREG)(ULONG,FN_NOTIFICATION,PVOID,PVOID*);
static PVOID g_notificationCookie;
static void NTAPI DllNotification(ULONG reason,const ID_LDR_DATA*data,PVOID ctx){(void)ctx;if(reason==1&&data)PatchModuleIAT((HMODULE)data->Loaded.DllBase);}
static void RegisterDllNotifications(void){HMODULE nt=GetModuleHandleW(L"ntdll.dll");if(nt){FN_LDRREG p=(FN_LDRREG)GetProcAddress(nt,"LdrRegisterDllNotification");if(p)p(0,DllNotification,NULL,&g_notificationCookie);}}
#ifndef IDV33_UNIT_TEST
BOOL WINAPI DllMain(HINSTANCE inst,DWORD reason,LPVOID reserved){
    (void)reserved;if(reason==DLL_PROCESS_ATTACH){
        DisableThreadLibraryCalls(inst);g_selfModule=(HMODULE)inst;
        UINT n=GetSystemDirectoryW(g_systemDir,MAX_PATH);if(n&&n<MAX_PATH)g_systemDirLen=n;
        ResolveRealProcs();if(!g_realReady||!InitializeIdentity())return TRUE; /* forwarding still works */
        g_tlsGuard=TlsAlloc();if(g_tlsGuard==TLS_OUT_OF_INDEXES){g_identityReady=FALSE;return TRUE;}
        /* IAT slots/callbacks outlive a casual FreeLibrary. Keep this candidate
         * resident after activation rather than leave dangling hook pointers. */
        HMODULE pinned=NULL;
        if(!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS|GET_MODULE_HANDLE_EX_FLAG_PIN,(LPCWSTR)&DllMain,&pinned)){
            g_identityReady=FALSE;TlsFree(g_tlsGuard);g_tlsGuard=TLS_OUT_OF_INDEXES;return TRUE;}
        PatchAllModules();RegisterDllNotifications();
    }return TRUE;
}
#endif
