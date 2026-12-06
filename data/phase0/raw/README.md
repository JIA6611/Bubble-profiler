# Raw Phase 0 Data

Large raw artifacts (Nsight `.nsys-rep`, `.ncu-rep`, SQLite, binary buffers) are intentionally
ignored by Git. When an artifact is too large to commit:

1. Keep it on the DGX Spark and record its local absolute path.
2. Record file size, type, and SHA256 in the corresponding report.
3. Commit the exact collection script, command, and code commit hash.

Small raw CSVs may be force-added only when the report explains why and includes a checksum.

Do not fabricate or "clean up" raw data. Failed runs are part of the record.
