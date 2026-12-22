#import <Foundation/Foundation.h>
#include <string>

bool WCRCodexConfigure();
void WCRCodexStop();
uint64_t WCRCodexGeneration();
void WCRCodexObserve(uint64_t generation, uint32_t type, uint64_t messageID, uint32_t created,
                     const std::string &from, const std::string &to,
                     const std::string &sender, const std::string &content);

bool WCRProbeActive();
void WCRProbeIncoming(const std::string &from, const std::string &sender,
                      const std::string &content, uint32_t created);

bool WCRQueryEnabled();
void WCRQueryObserve(uint64_t mid, uint32_t created, const std::string &from,
                     const std::string &to, const std::string &sender, const std::string &content);
