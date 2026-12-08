# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2026 Eivind Bøhler
#
# The interpolation table comes from the source code of Nuked-SC55,
# https://github.com/jcmoyer/Nuked-SC55:
#   Copyright (C) 2021, 2024 nukeykt
#   Modified by J.C. Moyer
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.

"""Interpolation coefficient table, transcribed from math-pitch.md S9.1.

Three columns x 128 entries, unsigned 12-bit, indexed by r = PHASE[13:7].
This is the normative copy in the bundle; do not "improve" it.
"""

INTERP_LUT = [
    # column A (tap applied to fetch 0)
    [
        3385, 3401, 3417, 3432, 3448, 3463, 3478, 3492,
        3506, 3521, 3534, 3548, 3562, 3575, 3588, 3601,
        3614, 3626, 3638, 3650, 3662, 3673, 3685, 3696,
        3707, 3718, 3728, 3739, 3749, 3759, 3768, 3778,
        3787, 3796, 3805, 3814, 3823, 3831, 3839, 3847,
        3855, 3863, 3870, 3878, 3885, 3892, 3899, 3905,
        3912, 3918, 3924, 3930, 3936, 3942, 3948, 3953,
        3958, 3963, 3968, 3973, 3978, 3983, 3987, 3991,
        3995, 4000, 4004, 4007, 4011, 4015, 4018, 4022,
        4025, 4028, 4031, 4034, 4037, 4040, 4042, 4045,
        4047, 4050, 4052, 4054, 4057, 4059, 4061, 4063,
        4064, 4066, 4068, 4070, 4071, 4073, 4074, 4076,
        4077, 4078, 4079, 4081, 4082, 4083, 4084, 4085,
        4086, 4086, 4087, 4088, 4089, 4089, 4090, 4091,
        4091, 4092, 4092, 4093, 4093, 4094, 4094, 4094,
        4094, 4095, 4095, 4095, 4095, 4095, 4095, 4095,
    ],
    # column B (tap applied to fetch 1)
    [
        710, 726, 742, 758, 775, 792, 809, 826,
        844, 861, 879, 897, 915, 933, 952, 971,
        990, 1009, 1028, 1047, 1067, 1087, 1106, 1126,
        1147, 1167, 1188, 1208, 1229, 1250, 1271, 1292,
        1314, 1335, 1357, 1379, 1400, 1423, 1445, 1467,
        1489, 1512, 1534, 1557, 1580, 1602, 1625, 1648,
        1671, 1695, 1718, 1741, 1764, 1788, 1811, 1835,
        1858, 1882, 1906, 1929, 1953, 1977, 2000, 2024,
        2048, 2069, 2095, 2119, 2143, 2166, 2190, 2214,
        2237, 2261, 2284, 2308, 2331, 2355, 2378, 2401,
        2425, 2448, 2471, 2494, 2517, 2539, 2562, 2585,
        2607, 2630, 2652, 2674, 2696, 2718, 2740, 2762,
        2783, 2805, 2826, 2847, 2868, 2889, 2910, 2931,
        2951, 2971, 2991, 3011, 3031, 3051, 3070, 3089,
        3108, 3127, 3146, 3164, 3182, 3200, 3218, 3236,
        3253, 3271, 3288, 3304, 3321, 3338, 3354, 3370,
    ],
    # column C (tap applied to fetch 2)
    [
        0, 0, 0, 1, 1, 1, 2, 2,
        3, 3, 3, 4, 4, 5, 5, 6,
        6, 7, 8, 8, 9, 10, 10, 11,
        12, 13, 14, 15, 16, 17, 18, 19,
        20, 22, 23, 24, 26, 27, 29, 30,
        32, 34, 36, 38, 40, 42, 44, 46,
        49, 51, 53, 56, 59, 62, 65, 68,
        71, 74, 77, 81, 84, 88, 92, 96,
        100, 104, 109, 113, 118, 122, 127, 132,
        137, 143, 148, 154, 160, 165, 171, 178,
        184, 191, 197, 204, 211, 219, 226, 234,
        241, 249, 257, 266, 274, 283, 292, 301,
        310, 319, 329, 339, 349, 359, 369, 380,
        391, 402, 413, 424, 436, 448, 460, 472,
        484, 497, 510, 523, 536, 549, 563, 577,
        591, 605, 619, 634, 648, 663, 679, 694,
    ],
]

assert all(len(c) == 128 for c in INTERP_LUT)
