#pragma once

/// Makes this process the parent of every process its children leave behind
/// (Linux's subreaper), so that they can be found, ended and waited for.
/// 0, or errno.
int lanes_adopt_orphans(void);
