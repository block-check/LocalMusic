#ifndef LM_HTTP_RULES_H
#define LM_HTTP_RULES_H

/* Portable production validation shared by the loopback proxy and host tests.
 * All string arguments are NUL-terminated ASCII. No allocation or I/O. */
int LMParseUnsigned(const char *text, unsigned long long *number);
int LMValidByteRange(const char *value);
int LMParseContentRange(const char *value, int unsatisfied, unsigned long long *length);
int LMParseRequestLine(const char *line, const char *capabilityPath, int *head);

#endif
