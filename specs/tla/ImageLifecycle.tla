---- MODULE ImageLifecycle ----
EXTENDS Naturals, FiniteSets

CONSTANTS
    MaxUploadSlots

VARIABLES
    allowPrivateLan,
    activeUploads,
    imgStatus,
    imgSource,
    imgUrlClass,
    dvExists,
    dsReady,
    sessionTokenIssued,
    sessionTokenConsumed,
    sessionHolder,
    cdiStreamOpen,
    activeClones,
    vmPhase,
    vmImage,
    vmHasCloudInit,
    k8sSecretExists,
    gitPlaintextSecret

vars == <<
    allowPrivateLan,
    activeUploads,
    imgStatus,
    imgSource,
    imgUrlClass,
    dvExists,
    dsReady,
    sessionTokenIssued,
    sessionTokenConsumed,
    sessionHolder,
    cdiStreamOpen,
    activeClones,
    vmPhase,
    vmImage,
    vmHasCloudInit,
    k8sSecretExists,
    gitPlaintextSecret
>>

Images == {"img1", "img2"}
Sessions == {"s1", "s2"}
VMs == {"vm1", "vm2"}

ImageStatuses == {
    "Absent",
    "PendingUpload",
    "Uploading",
    "Importing",
    "Ready",
    "Failed",
    "Deleting"
}

SourceTypes == {"None", "Upload", "URL", "OCI"}
UrlClasses == {"None", "PublicHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}
SessionHolders == {"None", "s1", "s2"}
VMPhases == {"Absent", "Cloning", "Running"}
VMImageRefs == {"None", "img1", "img2"}

UploadingImageSet ==
    {i \in Images : imgStatus[i] = "Uploading"}

CloningVMsFor(i) ==
    {v \in VMs : vmPhase[v] = "Cloning" /\ vmImage[v] = i}

Init ==
    /\ allowPrivateLan \in BOOLEAN
    /\ activeUploads = 0
    /\ imgStatus = [i \in Images |-> "Absent"]
    /\ imgSource = [i \in Images |-> "None"]
    /\ imgUrlClass = [i \in Images |-> "None"]
    /\ dvExists = [i \in Images |-> FALSE]
    /\ dsReady = [i \in Images |-> FALSE]
    /\ sessionTokenIssued = [i \in Images |-> "None"]
    /\ sessionTokenConsumed = [i \in Images |-> FALSE]
    /\ sessionHolder = [i \in Images |-> "None"]
    /\ cdiStreamOpen = [i \in Images |-> FALSE]
    /\ activeClones = [i \in Images |-> 0]
    /\ vmPhase = [v \in VMs |-> "Absent"]
    /\ vmImage = [v \in VMs |-> "None"]
    /\ vmHasCloudInit = [v \in VMs |-> FALSE]
    /\ k8sSecretExists = [v \in VMs |-> FALSE]
    /\ gitPlaintextSecret = [v \in VMs |-> FALSE]

\* 1. Browser Direct Upload: Step 1 (InitImageUpload RPC)
\* Creates CDI DataVolume (upload source + immediate bind annotation) & DataSource,
\* and mints a single-use upload session token bound to session s.
InitImageUpload(i, s) ==
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "PendingUpload"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "Upload"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = TRUE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionTokenIssued' = [sessionTokenIssued EXCEPT ![i] = s]
    /\ sessionTokenConsumed' = [sessionTokenConsumed EXCEPT ![i] = FALSE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* 1b. Browser Direct Upload: Step 2 (POST /api/v1/images/{id}/upload)
\* Atomically claims the single-use session token, acquires bounded upload semaphore,
\* validates 36 KiB magic header & MaxBytes cap, and opens internal HTTPS stream to cdi-uploadproxy.
StartUploadStream(i, s) ==
    /\ imgStatus[i] = "PendingUpload"
    /\ imgSource[i] = "Upload"
    /\ sessionTokenIssued[i] = s
    /\ sessionTokenConsumed[i] = FALSE
    /\ sessionHolder[i] = "None"
    /\ activeUploads < MaxUploadSlots
    /\ dvExists[i] = TRUE
    /\ activeUploads' = activeUploads + 1
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Uploading"]
    /\ sessionTokenConsumed' = [sessionTokenConsumed EXCEPT ![i] = TRUE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = s]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = TRUE]
    /\ UNCHANGED <<allowPrivateLan, imgSource, imgUrlClass, dvExists, dsReady, sessionTokenIssued, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* Magic-byte / virtual-size / MaxBytes rejection before or during stream:
\* Immediately closes cdi-uploadproxy stream, frees upload slot, and deletes partial DataVolume/PVC.
AbortOrDisconnectUpload(i) ==
    /\ \/ imgStatus[i] = "PendingUpload"
       \/ imgStatus[i] = "Uploading"
    /\ imgSource[i] = "Upload"
    /\ activeUploads' = IF imgStatus[i] = "Uploading" THEN activeUploads - 1 ELSE activeUploads
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Failed"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, imgSource, imgUrlClass, sessionTokenIssued, sessionTokenConsumed, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* Upload stream finishes 100% and CDI converts/populates PVC -> DataSource Ready=True.
CompleteUploadStream(i, s) ==
    /\ imgStatus[i] = "Uploading"
    /\ imgSource[i] = "Upload"
    /\ sessionHolder[i] = s
    /\ cdiStreamOpen[i] = TRUE
    /\ dvExists[i] = TRUE
    /\ activeUploads > 0
    /\ activeUploads' = activeUploads - 1
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ dsReady' = [dsReady EXCEPT ![i] = TRUE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, imgSource, imgUrlClass, dvExists, sessionTokenIssued, sessionTokenConsumed, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* 2. HTTP/HTTPS URL Import with Strict SSRF Gate:
\* Metadata/link-local (169.254.0.0/16), loopback, and K8s Pod/Service/Node CIDRs are unconditionally blocked;
\* RFC1918 LAN mirrors are allowed ONLY when allowPrivateLan = TRUE.
CreateImageFromUrl(i, uClass) ==
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ uClass \in {"PublicHTTPS", "PrivateLAN", "MetadataOrClusterInternal"}
    /\ uClass # "MetadataOrClusterInternal"
    /\ (uClass = "PrivateLAN" => allowPrivateLan = TRUE)
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Importing"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "URL"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = uClass]
    /\ dvExists' = [dvExists EXCEPT ![i] = TRUE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionTokenIssued' = [sessionTokenIssued EXCEPT ![i] = "None"]
    /\ sessionTokenConsumed' = [sessionTokenConsumed EXCEPT ![i] = FALSE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

CompleteUrlImport(i) ==
    /\ imgStatus[i] = "Importing"
    /\ imgSource[i] = "URL"
    /\ dvExists[i] = TRUE
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ dsReady' = [dsReady EXCEPT ![i] = TRUE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgSource, imgUrlClass, dvExists, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

FailUrlImport(i) ==
    /\ imgStatus[i] = "Importing"
    /\ imgSource[i] = "URL"
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Failed"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgSource, imgUrlClass, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* 3. OCI containerDisk Catalog Registration: instant Ready, no Golden PVC needed.
RegisterOciImage(i) ==
    /\ imgStatus[i] = "Absent"
    /\ activeClones[i] = 0
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Ready"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "OCI"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionTokenIssued' = [sessionTokenIssued EXCEPT ![i] = "None"]
    /\ sessionTokenConsumed' = [sessionTokenConsumed EXCEPT ![i] = FALSE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

\* 4. VM Launch from Catalog Image + Zero-Plaintext cloudInitNoCloud SecretRef
LaunchVmFromCatalog(v, i, withCloudInit) ==
    /\ vmPhase[v] = "Absent"
    /\ imgStatus[i] = "Ready"
    /\ vmImage' = [vmImage EXCEPT ![v] = i]
    /\ vmHasCloudInit' = [vmHasCloudInit EXCEPT ![v] = withCloudInit]
    /\ k8sSecretExists' = [k8sSecretExists EXCEPT ![v] = withCloudInit]
    /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
    /\ IF imgSource[i] \in {"Upload", "URL"}
       THEN /\ dsReady[i] = TRUE
            /\ dvExists[i] = TRUE
            /\ vmPhase' = [vmPhase EXCEPT ![v] = "Cloning"]
            /\ activeClones' = [activeClones EXCEPT ![i] = activeClones[i] + 1]
       ELSE /\ vmPhase' = [vmPhase EXCEPT ![v] = "Running"]
            /\ UNCHANGED activeClones
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass, dvExists, dsReady, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen>>

FinishVmClone(v) ==
    /\ vmPhase[v] = "Cloning"
    /\ LET i == vmImage[v] IN
       /\ i \in Images
       /\ activeClones[i] > 0
       /\ activeClones' = [activeClones EXCEPT ![i] = activeClones[i] - 1]
       /\ vmPhase' = [vmPhase EXCEPT ![v] = "Running"]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass, dvExists, dsReady, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

DeleteVm(v) ==
    /\ vmPhase[v] \in {"Cloning", "Running"}
    /\ LET i == vmImage[v] IN
       /\ activeClones' =
            IF vmPhase[v] = "Cloning" /\ i \in Images
            THEN [activeClones EXCEPT ![i] = activeClones[i] - 1]
            ELSE activeClones
    /\ vmPhase' = [vmPhase EXCEPT ![v] = "Absent"]
    /\ vmImage' = [vmImage EXCEPT ![v] = "None"]
    /\ vmHasCloudInit' = [vmHasCloudInit EXCEPT ![v] = FALSE]
    /\ k8sSecretExists' = [k8sSecretExists EXCEPT ![v] = FALSE]
    /\ gitPlaintextSecret' = [gitPlaintextSecret EXCEPT ![v] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgStatus, imgSource, imgUrlClass, dvExists, dsReady, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen>>

\* 5. Safe DeleteImage: refused while active CDI clones or active upload stream exist.
BeginDeleteImage(i) ==
    /\ imgStatus[i] \in {"Ready", "Failed"}
    /\ activeClones[i] = 0
    /\ cdiStreamOpen[i] = FALSE
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Deleting"]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, imgSource, imgUrlClass, dvExists, sessionTokenIssued, sessionTokenConsumed, sessionHolder, cdiStreamOpen, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

FinalizeDeleteImage(i) ==
    /\ imgStatus[i] = "Deleting"
    /\ activeClones[i] = 0
    /\ imgStatus' = [imgStatus EXCEPT ![i] = "Absent"]
    /\ imgSource' = [imgSource EXCEPT ![i] = "None"]
    /\ imgUrlClass' = [imgUrlClass EXCEPT ![i] = "None"]
    /\ dvExists' = [dvExists EXCEPT ![i] = FALSE]
    /\ dsReady' = [dsReady EXCEPT ![i] = FALSE]
    /\ sessionTokenIssued' = [sessionTokenIssued EXCEPT ![i] = "None"]
    /\ sessionTokenConsumed' = [sessionTokenConsumed EXCEPT ![i] = FALSE]
    /\ sessionHolder' = [sessionHolder EXCEPT ![i] = "None"]
    /\ cdiStreamOpen' = [cdiStreamOpen EXCEPT ![i] = FALSE]
    /\ UNCHANGED <<allowPrivateLan, activeUploads, activeClones, vmPhase, vmImage, vmHasCloudInit, k8sSecretExists, gitPlaintextSecret>>

Next ==
    \/ \E i \in Images, s \in Sessions : InitImageUpload(i, s)
    \/ \E i \in Images, s \in Sessions : StartUploadStream(i, s)
    \/ \E i \in Images : AbortOrDisconnectUpload(i)
    \/ \E i \in Images, s \in Sessions : CompleteUploadStream(i, s)
    \/ \E i \in Images, u \in UrlClasses : CreateImageFromUrl(i, u)
    \/ \E i \in Images : CompleteUrlImport(i)
    \/ \E i \in Images : FailUrlImport(i)
    \/ \E i \in Images : RegisterOciImage(i)
    \/ \E v \in VMs, i \in Images, ci \in BOOLEAN : LaunchVmFromCatalog(v, i, ci)
    \/ \E v \in VMs : FinishVmClone(v)
    \/ \E v \in VMs : DeleteVm(v)
    \/ \E i \in Images : BeginDeleteImage(i)
    \/ \E i \in Images : FinalizeDeleteImage(i)

Spec == Init /\ [][Next]_vars

\* --- Safety Invariants ---

TypeOK ==
    /\ allowPrivateLan \in BOOLEAN
    /\ activeUploads \in 0..MaxUploadSlots
    /\ imgStatus \in [Images -> ImageStatuses]
    /\ imgSource \in [Images -> SourceTypes]
    /\ imgUrlClass \in [Images -> UrlClasses]
    /\ dvExists \in [Images -> BOOLEAN]
    /\ dsReady \in [Images -> BOOLEAN]
    /\ sessionTokenIssued \in [Images -> SessionHolders]
    /\ sessionTokenConsumed \in [Images -> BOOLEAN]
    /\ sessionHolder \in [Images -> SessionHolders]
    /\ cdiStreamOpen \in [Images -> BOOLEAN]
    /\ activeClones \in [Images -> 0..Cardinality(VMs)]
    /\ vmPhase \in [VMs -> VMPhases]
    /\ vmImage \in [VMs -> VMImageRefs]
    /\ vmHasCloudInit \in [VMs -> BOOLEAN]
    /\ k8sSecretExists \in [VMs -> BOOLEAN]
    /\ gitPlaintextSecret \in [VMs -> BOOLEAN]

UploadConcurrencyBounded ==
    /\ activeUploads <= MaxUploadSlots
    /\ activeUploads = Cardinality(UploadingImageSet)

SingleUseUploadSession ==
    \A i \in Images :
        (imgStatus[i] = "Uploading") =>
            /\ sessionTokenConsumed[i] = TRUE
            /\ sessionHolder[i] # "None"
            /\ sessionHolder[i] = sessionTokenIssued[i]
            /\ cdiStreamOpen[i] = TRUE

SSRFMetadataNeverImported ==
    \A i \in Images :
        /\ imgUrlClass[i] # "MetadataOrClusterInternal"
        /\ (imgUrlClass[i] = "PrivateLAN" => allowPrivateLan = TRUE)

VMNeverClonesUnreadyImage ==
    \A v \in VMs :
        (vmPhase[v] = "Cloning") =>
            /\ vmImage[v] \in Images
            /\ LET i == vmImage[v] IN
               /\ imgStatus[i] = "Ready"
               /\ imgSource[i] \in {"Upload", "URL"}
               /\ dvExists[i] = TRUE
               /\ dsReady[i] = TRUE

ActiveCloneCountExact ==
    \A i \in Images :
        activeClones[i] = Cardinality(CloningVMsFor(i))

NoDeleteDuringActiveClone ==
    \A i \in Images :
        (imgStatus[i] \in {"Deleting", "Absent"}) => activeClones[i] = 0

NoPlaintextCloudInitInGit ==
    \A v \in VMs :
        /\ gitPlaintextSecret[v] = FALSE
        /\ ((vmPhase[v] \in {"Cloning", "Running"} /\ vmHasCloudInit[v]) => k8sSecretExists[v] = TRUE)
        /\ (vmPhase[v] = "Absent" => k8sSecretExists[v] = FALSE)

NoOrphanUploadOrFailedVolumes ==
    \A i \in Images :
        /\ (imgStatus[i] \in {"Absent", "Failed"} => (dvExists[i] = FALSE /\ dsReady[i] = FALSE /\ cdiStreamOpen[i] = FALSE))
        /\ (imgSource[i] = "OCI" => (dvExists[i] = FALSE /\ dsReady[i] = FALSE /\ cdiStreamOpen[i] = FALSE))
        /\ (imgStatus[i] # "Uploading" => (cdiStreamOpen[i] = FALSE /\ sessionHolder[i] = "None"))

ReadyGoldenImageHasDataSource ==
    \A i \in Images :
        (imgStatus[i] = "Ready" /\ imgSource[i] \in {"Upload", "URL"}) =>
            (dvExists[i] = TRUE /\ dsReady[i] = TRUE)

====
