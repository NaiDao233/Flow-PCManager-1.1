EXTERN g_wtsProcs:QWORD
EXTERN ResolveWtsProc:PROC
.code

HwWtsLazyCommon PROC
    sub rsp, 88h
    mov [rsp+20h], rcx
    mov [rsp+28h], rdx
    mov [rsp+30h], r8
    mov [rsp+38h], r9
    movaps [rsp+40h], xmm0
    movaps [rsp+50h], xmm1
    movaps [rsp+60h], xmm2
    movaps [rsp+70h], xmm3
    mov ecx, r10d
    call ResolveWtsProc
    movaps xmm3, [rsp+70h]
    movaps xmm2, [rsp+60h]
    movaps xmm1, [rsp+50h]
    movaps xmm0, [rsp+40h]
    mov r9,  [rsp+38h]
    mov r8,  [rsp+30h]
    mov rdx, [rsp+28h]
    mov rcx, [rsp+20h]
    add rsp, 88h
    jmp rax
HwWtsLazyCommon ENDP

PUBLIC HwWtsThunk_0
HwWtsThunk_0 PROC
    mov rax, qword ptr [g_wtsProcs + 0]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 0
    jmp HwWtsLazyCommon
HwWtsThunk_0 ENDP
PUBLIC HwWtsThunk_1
HwWtsThunk_1 PROC
    mov rax, qword ptr [g_wtsProcs + 8]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 1
    jmp HwWtsLazyCommon
HwWtsThunk_1 ENDP
PUBLIC HwWtsThunk_2
HwWtsThunk_2 PROC
    mov rax, qword ptr [g_wtsProcs + 16]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 2
    jmp HwWtsLazyCommon
HwWtsThunk_2 ENDP
PUBLIC HwWtsThunk_3
HwWtsThunk_3 PROC
    mov rax, qword ptr [g_wtsProcs + 24]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 3
    jmp HwWtsLazyCommon
HwWtsThunk_3 ENDP
PUBLIC HwWtsThunk_4
HwWtsThunk_4 PROC
    mov rax, qword ptr [g_wtsProcs + 32]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 4
    jmp HwWtsLazyCommon
HwWtsThunk_4 ENDP
PUBLIC HwWtsThunk_5
HwWtsThunk_5 PROC
    mov rax, qword ptr [g_wtsProcs + 40]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 5
    jmp HwWtsLazyCommon
HwWtsThunk_5 ENDP
PUBLIC HwWtsThunk_6
HwWtsThunk_6 PROC
    mov rax, qword ptr [g_wtsProcs + 48]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 6
    jmp HwWtsLazyCommon
HwWtsThunk_6 ENDP
PUBLIC HwWtsThunk_7
HwWtsThunk_7 PROC
    mov rax, qword ptr [g_wtsProcs + 56]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 7
    jmp HwWtsLazyCommon
HwWtsThunk_7 ENDP
PUBLIC HwWtsThunk_8
HwWtsThunk_8 PROC
    mov rax, qword ptr [g_wtsProcs + 64]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 8
    jmp HwWtsLazyCommon
HwWtsThunk_8 ENDP
PUBLIC HwWtsThunk_9
HwWtsThunk_9 PROC
    mov rax, qword ptr [g_wtsProcs + 72]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 9
    jmp HwWtsLazyCommon
HwWtsThunk_9 ENDP
PUBLIC HwWtsThunk_10
HwWtsThunk_10 PROC
    mov rax, qword ptr [g_wtsProcs + 80]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 10
    jmp HwWtsLazyCommon
HwWtsThunk_10 ENDP
PUBLIC HwWtsThunk_11
HwWtsThunk_11 PROC
    mov rax, qword ptr [g_wtsProcs + 88]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 11
    jmp HwWtsLazyCommon
HwWtsThunk_11 ENDP
PUBLIC HwWtsThunk_12
HwWtsThunk_12 PROC
    mov rax, qword ptr [g_wtsProcs + 96]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 12
    jmp HwWtsLazyCommon
HwWtsThunk_12 ENDP
PUBLIC HwWtsThunk_13
HwWtsThunk_13 PROC
    mov rax, qword ptr [g_wtsProcs + 104]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 13
    jmp HwWtsLazyCommon
HwWtsThunk_13 ENDP
PUBLIC HwWtsThunk_14
HwWtsThunk_14 PROC
    mov rax, qword ptr [g_wtsProcs + 112]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 14
    jmp HwWtsLazyCommon
HwWtsThunk_14 ENDP
PUBLIC HwWtsThunk_15
HwWtsThunk_15 PROC
    mov rax, qword ptr [g_wtsProcs + 120]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 15
    jmp HwWtsLazyCommon
HwWtsThunk_15 ENDP
PUBLIC HwWtsThunk_16
HwWtsThunk_16 PROC
    mov rax, qword ptr [g_wtsProcs + 128]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 16
    jmp HwWtsLazyCommon
HwWtsThunk_16 ENDP
PUBLIC HwWtsThunk_17
HwWtsThunk_17 PROC
    mov rax, qword ptr [g_wtsProcs + 136]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 17
    jmp HwWtsLazyCommon
HwWtsThunk_17 ENDP
PUBLIC HwWtsThunk_18
HwWtsThunk_18 PROC
    mov rax, qword ptr [g_wtsProcs + 144]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 18
    jmp HwWtsLazyCommon
HwWtsThunk_18 ENDP
PUBLIC HwWtsThunk_19
HwWtsThunk_19 PROC
    mov rax, qword ptr [g_wtsProcs + 152]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 19
    jmp HwWtsLazyCommon
HwWtsThunk_19 ENDP
PUBLIC HwWtsThunk_20
HwWtsThunk_20 PROC
    mov rax, qword ptr [g_wtsProcs + 160]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 20
    jmp HwWtsLazyCommon
HwWtsThunk_20 ENDP
PUBLIC HwWtsThunk_21
HwWtsThunk_21 PROC
    mov rax, qword ptr [g_wtsProcs + 168]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 21
    jmp HwWtsLazyCommon
HwWtsThunk_21 ENDP
PUBLIC HwWtsThunk_22
HwWtsThunk_22 PROC
    mov rax, qword ptr [g_wtsProcs + 176]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 22
    jmp HwWtsLazyCommon
HwWtsThunk_22 ENDP
PUBLIC HwWtsThunk_23
HwWtsThunk_23 PROC
    mov rax, qword ptr [g_wtsProcs + 184]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 23
    jmp HwWtsLazyCommon
HwWtsThunk_23 ENDP
PUBLIC HwWtsThunk_24
HwWtsThunk_24 PROC
    mov rax, qword ptr [g_wtsProcs + 192]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 24
    jmp HwWtsLazyCommon
HwWtsThunk_24 ENDP
PUBLIC HwWtsThunk_25
HwWtsThunk_25 PROC
    mov rax, qword ptr [g_wtsProcs + 200]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 25
    jmp HwWtsLazyCommon
HwWtsThunk_25 ENDP
PUBLIC HwWtsThunk_26
HwWtsThunk_26 PROC
    mov rax, qword ptr [g_wtsProcs + 208]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 26
    jmp HwWtsLazyCommon
HwWtsThunk_26 ENDP
PUBLIC HwWtsThunk_27
HwWtsThunk_27 PROC
    mov rax, qword ptr [g_wtsProcs + 216]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 27
    jmp HwWtsLazyCommon
HwWtsThunk_27 ENDP
PUBLIC HwWtsThunk_28
HwWtsThunk_28 PROC
    mov rax, qword ptr [g_wtsProcs + 224]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 28
    jmp HwWtsLazyCommon
HwWtsThunk_28 ENDP
PUBLIC HwWtsThunk_29
HwWtsThunk_29 PROC
    mov rax, qword ptr [g_wtsProcs + 232]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 29
    jmp HwWtsLazyCommon
HwWtsThunk_29 ENDP
PUBLIC HwWtsThunk_30
HwWtsThunk_30 PROC
    mov rax, qword ptr [g_wtsProcs + 240]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 30
    jmp HwWtsLazyCommon
HwWtsThunk_30 ENDP
PUBLIC HwWtsThunk_31
HwWtsThunk_31 PROC
    mov rax, qword ptr [g_wtsProcs + 248]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 31
    jmp HwWtsLazyCommon
HwWtsThunk_31 ENDP
PUBLIC HwWtsThunk_32
HwWtsThunk_32 PROC
    mov rax, qword ptr [g_wtsProcs + 256]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 32
    jmp HwWtsLazyCommon
HwWtsThunk_32 ENDP
PUBLIC HwWtsThunk_33
HwWtsThunk_33 PROC
    mov rax, qword ptr [g_wtsProcs + 264]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 33
    jmp HwWtsLazyCommon
HwWtsThunk_33 ENDP
PUBLIC HwWtsThunk_34
HwWtsThunk_34 PROC
    mov rax, qword ptr [g_wtsProcs + 272]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 34
    jmp HwWtsLazyCommon
HwWtsThunk_34 ENDP
PUBLIC HwWtsThunk_35
HwWtsThunk_35 PROC
    mov rax, qword ptr [g_wtsProcs + 280]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 35
    jmp HwWtsLazyCommon
HwWtsThunk_35 ENDP
PUBLIC HwWtsThunk_36
HwWtsThunk_36 PROC
    mov rax, qword ptr [g_wtsProcs + 288]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 36
    jmp HwWtsLazyCommon
HwWtsThunk_36 ENDP
PUBLIC HwWtsThunk_37
HwWtsThunk_37 PROC
    mov rax, qword ptr [g_wtsProcs + 296]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 37
    jmp HwWtsLazyCommon
HwWtsThunk_37 ENDP
PUBLIC HwWtsThunk_38
HwWtsThunk_38 PROC
    mov rax, qword ptr [g_wtsProcs + 304]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 38
    jmp HwWtsLazyCommon
HwWtsThunk_38 ENDP
PUBLIC HwWtsThunk_39
HwWtsThunk_39 PROC
    mov rax, qword ptr [g_wtsProcs + 312]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 39
    jmp HwWtsLazyCommon
HwWtsThunk_39 ENDP
PUBLIC HwWtsThunk_40
HwWtsThunk_40 PROC
    mov rax, qword ptr [g_wtsProcs + 320]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 40
    jmp HwWtsLazyCommon
HwWtsThunk_40 ENDP
PUBLIC HwWtsThunk_41
HwWtsThunk_41 PROC
    mov rax, qword ptr [g_wtsProcs + 328]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 41
    jmp HwWtsLazyCommon
HwWtsThunk_41 ENDP
PUBLIC HwWtsThunk_42
HwWtsThunk_42 PROC
    mov rax, qword ptr [g_wtsProcs + 336]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 42
    jmp HwWtsLazyCommon
HwWtsThunk_42 ENDP
PUBLIC HwWtsThunk_43
HwWtsThunk_43 PROC
    mov rax, qword ptr [g_wtsProcs + 344]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 43
    jmp HwWtsLazyCommon
HwWtsThunk_43 ENDP
PUBLIC HwWtsThunk_44
HwWtsThunk_44 PROC
    mov rax, qword ptr [g_wtsProcs + 352]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 44
    jmp HwWtsLazyCommon
HwWtsThunk_44 ENDP
PUBLIC HwWtsThunk_45
HwWtsThunk_45 PROC
    mov rax, qword ptr [g_wtsProcs + 360]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 45
    jmp HwWtsLazyCommon
HwWtsThunk_45 ENDP
PUBLIC HwWtsThunk_46
HwWtsThunk_46 PROC
    mov rax, qword ptr [g_wtsProcs + 368]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 46
    jmp HwWtsLazyCommon
HwWtsThunk_46 ENDP
PUBLIC HwWtsThunk_47
HwWtsThunk_47 PROC
    mov rax, qword ptr [g_wtsProcs + 376]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 47
    jmp HwWtsLazyCommon
HwWtsThunk_47 ENDP
PUBLIC HwWtsThunk_48
HwWtsThunk_48 PROC
    mov rax, qword ptr [g_wtsProcs + 384]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 48
    jmp HwWtsLazyCommon
HwWtsThunk_48 ENDP
PUBLIC HwWtsThunk_49
HwWtsThunk_49 PROC
    mov rax, qword ptr [g_wtsProcs + 392]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 49
    jmp HwWtsLazyCommon
HwWtsThunk_49 ENDP
PUBLIC HwWtsThunk_50
HwWtsThunk_50 PROC
    mov rax, qword ptr [g_wtsProcs + 400]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 50
    jmp HwWtsLazyCommon
HwWtsThunk_50 ENDP
PUBLIC HwWtsThunk_51
HwWtsThunk_51 PROC
    mov rax, qword ptr [g_wtsProcs + 408]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 51
    jmp HwWtsLazyCommon
HwWtsThunk_51 ENDP
PUBLIC HwWtsThunk_52
HwWtsThunk_52 PROC
    mov rax, qword ptr [g_wtsProcs + 416]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 52
    jmp HwWtsLazyCommon
HwWtsThunk_52 ENDP
PUBLIC HwWtsThunk_53
HwWtsThunk_53 PROC
    mov rax, qword ptr [g_wtsProcs + 424]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 53
    jmp HwWtsLazyCommon
HwWtsThunk_53 ENDP
PUBLIC HwWtsThunk_54
HwWtsThunk_54 PROC
    mov rax, qword ptr [g_wtsProcs + 432]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 54
    jmp HwWtsLazyCommon
HwWtsThunk_54 ENDP
PUBLIC HwWtsThunk_55
HwWtsThunk_55 PROC
    mov rax, qword ptr [g_wtsProcs + 440]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 55
    jmp HwWtsLazyCommon
HwWtsThunk_55 ENDP
PUBLIC HwWtsThunk_56
HwWtsThunk_56 PROC
    mov rax, qword ptr [g_wtsProcs + 448]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 56
    jmp HwWtsLazyCommon
HwWtsThunk_56 ENDP
PUBLIC HwWtsThunk_57
HwWtsThunk_57 PROC
    mov rax, qword ptr [g_wtsProcs + 456]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 57
    jmp HwWtsLazyCommon
HwWtsThunk_57 ENDP
PUBLIC HwWtsThunk_58
HwWtsThunk_58 PROC
    mov rax, qword ptr [g_wtsProcs + 464]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 58
    jmp HwWtsLazyCommon
HwWtsThunk_58 ENDP
PUBLIC HwWtsThunk_59
HwWtsThunk_59 PROC
    mov rax, qword ptr [g_wtsProcs + 472]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 59
    jmp HwWtsLazyCommon
HwWtsThunk_59 ENDP
PUBLIC HwWtsThunk_60
HwWtsThunk_60 PROC
    mov rax, qword ptr [g_wtsProcs + 480]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 60
    jmp HwWtsLazyCommon
HwWtsThunk_60 ENDP
PUBLIC HwWtsThunk_61
HwWtsThunk_61 PROC
    mov rax, qword ptr [g_wtsProcs + 488]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 61
    jmp HwWtsLazyCommon
HwWtsThunk_61 ENDP
PUBLIC HwWtsThunk_62
HwWtsThunk_62 PROC
    mov rax, qword ptr [g_wtsProcs + 496]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 62
    jmp HwWtsLazyCommon
HwWtsThunk_62 ENDP
PUBLIC HwWtsThunk_63
HwWtsThunk_63 PROC
    mov rax, qword ptr [g_wtsProcs + 504]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 63
    jmp HwWtsLazyCommon
HwWtsThunk_63 ENDP
PUBLIC HwWtsThunk_64
HwWtsThunk_64 PROC
    mov rax, qword ptr [g_wtsProcs + 512]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 64
    jmp HwWtsLazyCommon
HwWtsThunk_64 ENDP
PUBLIC HwWtsThunk_65
HwWtsThunk_65 PROC
    mov rax, qword ptr [g_wtsProcs + 520]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 65
    jmp HwWtsLazyCommon
HwWtsThunk_65 ENDP
PUBLIC HwWtsThunk_66
HwWtsThunk_66 PROC
    mov rax, qword ptr [g_wtsProcs + 528]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 66
    jmp HwWtsLazyCommon
HwWtsThunk_66 ENDP
PUBLIC HwWtsThunk_67
HwWtsThunk_67 PROC
    mov rax, qword ptr [g_wtsProcs + 536]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 67
    jmp HwWtsLazyCommon
HwWtsThunk_67 ENDP
PUBLIC HwWtsThunk_68
HwWtsThunk_68 PROC
    mov rax, qword ptr [g_wtsProcs + 544]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 68
    jmp HwWtsLazyCommon
HwWtsThunk_68 ENDP
PUBLIC HwWtsThunk_69
HwWtsThunk_69 PROC
    mov rax, qword ptr [g_wtsProcs + 552]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 69
    jmp HwWtsLazyCommon
HwWtsThunk_69 ENDP
PUBLIC HwWtsThunk_70
HwWtsThunk_70 PROC
    mov rax, qword ptr [g_wtsProcs + 560]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 70
    jmp HwWtsLazyCommon
HwWtsThunk_70 ENDP
PUBLIC HwWtsThunk_71
HwWtsThunk_71 PROC
    mov rax, qword ptr [g_wtsProcs + 568]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 71
    jmp HwWtsLazyCommon
HwWtsThunk_71 ENDP
PUBLIC HwWtsThunk_72
HwWtsThunk_72 PROC
    mov rax, qword ptr [g_wtsProcs + 576]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 72
    jmp HwWtsLazyCommon
HwWtsThunk_72 ENDP
PUBLIC HwWtsThunk_73
HwWtsThunk_73 PROC
    mov rax, qword ptr [g_wtsProcs + 584]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 73
    jmp HwWtsLazyCommon
HwWtsThunk_73 ENDP
PUBLIC HwWtsThunk_74
HwWtsThunk_74 PROC
    mov rax, qword ptr [g_wtsProcs + 592]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 74
    jmp HwWtsLazyCommon
HwWtsThunk_74 ENDP
PUBLIC HwWtsThunk_75
HwWtsThunk_75 PROC
    mov rax, qword ptr [g_wtsProcs + 600]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 75
    jmp HwWtsLazyCommon
HwWtsThunk_75 ENDP
PUBLIC HwWtsThunk_76
HwWtsThunk_76 PROC
    mov rax, qword ptr [g_wtsProcs + 608]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 76
    jmp HwWtsLazyCommon
HwWtsThunk_76 ENDP
PUBLIC HwWtsThunk_77
HwWtsThunk_77 PROC
    mov rax, qword ptr [g_wtsProcs + 616]
    test rax, rax
    jz short @F
    jmp rax
@@:
    mov r10d, 77
    jmp HwWtsLazyCommon
HwWtsThunk_77 ENDP
END
