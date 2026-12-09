#ifndef GLANCE_CWINDOWS_SHIM_H
#define GLANCE_CWINDOWS_SHIM_H

// The few SetupAPI and configuration-manager calls Glance uses to list COM
// ports, declared with plain C types. Including <setupapi.h> next to Swift's
// WinSDK module does not build (its headers clash as modules), so these
// mirror the SDK's prototypes and the 64-bit layout of SP_DEVINFO_DATA.
// The functions link from setupapi.lib and cfgmgr32.lib.
#ifdef _WIN32

typedef struct glance_guid {
    unsigned long Data1;
    unsigned short Data2;
    unsigned short Data3;
    unsigned char Data4[8];
} glance_guid;

// SP_DEVINFO_DATA
typedef struct glance_devinfo_data {
    unsigned long cbSize;
    glance_guid ClassGuid;
    unsigned long DevInst;
    unsigned long long Reserved;
} glance_devinfo_data;

__declspec(dllimport) void *__stdcall SetupDiGetClassDevsW(const glance_guid *ClassGuid, const unsigned short *Enumerator,
                                                           void *hwndParent, unsigned long Flags);
__declspec(dllimport) int __stdcall SetupDiDestroyDeviceInfoList(void *DeviceInfoSet);
__declspec(dllimport) int __stdcall SetupDiEnumDeviceInfo(void *DeviceInfoSet, unsigned long MemberIndex,
                                                         glance_devinfo_data *DeviceInfoData);
__declspec(dllimport) void *__stdcall SetupDiOpenDevRegKey(void *DeviceInfoSet, glance_devinfo_data *DeviceInfoData,
                                                          unsigned long Scope, unsigned long HwProfile,
                                                          unsigned long KeyType, unsigned long samDesired);
__declspec(dllimport) int __stdcall SetupDiGetDeviceRegistryPropertyW(void *DeviceInfoSet, glance_devinfo_data *DeviceInfoData,
                                                                     unsigned long Property, unsigned long *PropertyRegDataType,
                                                                     unsigned char *PropertyBuffer, unsigned long PropertyBufferSize,
                                                                     unsigned long *RequiredSize);
__declspec(dllimport) unsigned long __stdcall CM_Get_Parent(unsigned long *pdnDevInst, unsigned long dnDevInst, unsigned long ulFlags);
__declspec(dllimport) unsigned long __stdcall CM_Get_Device_IDW(unsigned long dnDevInst, unsigned short *Buffer,
                                                               unsigned long BufferLen, unsigned long ulFlags);

#endif

#endif
