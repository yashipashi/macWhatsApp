// Private pipe/exit protocol. Only fixed numbers go from the helper to the
// app. Never send a device-provided error string, filename or device ID.
#pragma once
typedef enum {
    MWUSBOK=0, MWUSBInvalid=1, MWUSBStorage=3, MWUSBIncomplete=4,
    MWUSBDevice=10, MWUSBTrust, MWUSBNotifications, MWUSBFiles, MWUSBService,
    MWUSBConnect, MWUSBVersion, MWUSBLockOpen, MWUSBLock, MWUSBRequest,
    MWUSBReceive, MWUSBDecode, MWUSBRejected, MWUSBDisconnected,
    MWUSBUpload, MWUSBDownload, MWUSBResponse, MWUSBDirectory, MWUSBMove,
    MWUSBRemove, MWUSBCopy, MWUSBCommand, MWUSBRead, MWUSBWrite,
    MWUSBPhoneCancelled, MWUSBTimeout, MWUSBFolder, MWUSBSelection,
    MWUSBAuthentication, MWUSBPreparing
} MWUSBStage;
