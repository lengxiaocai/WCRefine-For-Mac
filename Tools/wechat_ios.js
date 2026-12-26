"use strict";
// Fixed operations for the user's running development device. No persistent hooks.
const P = "pointer", str = s => Memory.allocUtf8String(s);
const fn = (s,r,...a) => new NativeFunction(Module.getGlobalExportByName(s),r,a);
const getClass = fn("objc_getClass",P,P), selector = fn("sel_registerName",P,P);
const cls = s => getClass(str(s)), sel = s => selector(str(s));
const call = (r, ...args) => fn("objc_msgSend",r,P,P,...args);
const invoke = call(P), sendOne = call(P,P), yes = call("bool"), number = call("uint32");
const ns = s => sendOne(cls("NSString"),sel("stringWithUTF8String:"),str(s));
const readString = o => o.isNull() ? "" : invoke(o,sel("UTF8String")).readUtf8String();
const supports = (o,s) => !o.isNull() && call("bool",P)(o,sel("respondsToSelector:"),sel(s));
const service = c => sendOne(invoke(cls("MMContext"),sel("currentContext")),sel("getService:"),cls(c));
const settings = {
  mute:["isChatStatusNotifyOpen","setContact:notifyOpen:sync:"],
  pin:["isContactSessionTop","setContact:sessionTop:sync:"],
  remark:["m_nsRemark","setContact:remark:"],
  label:["m_nsLabelIDList","setContact:labelIDList:"]
};
function scoped(f) {
  const pool = invoke(cls("NSAutoreleasePool"),sel("new"));
  try { return f(); } finally { call("void")(pool,sel("drain")); }
}
function manager(owner) {
  const m = service("CContactMgr");
  if (!supports(m,"getSelfContact")) throw Error("unavailable");
  const me = invoke(m,sel("getSelfContact"));
  if (!supports(me,"m_nsUsrName") || readString(invoke(me,sel("m_nsUsrName")))!==owner)
    throw Error("account changed");
  return m;
}
function contact(owner,id,action,label) {
  const m = manager(owner);
  const c = sendOne(m,sel("getContactByNameFromDB:"),ns(id));
  if (c.isNull() || readString(invoke(c,sel("m_nsUsrName")))!==id ||
      !(number(c,sel("m_uiType"))&1) || yes(c,sel("isChatroom")) || yes(c,sel("isBrandContact"))) return null;
  const key = action.endsWith("-label") ? "label" : action;
  const [getter,setter] = settings[key];
  if (!supports(c,getter) || !supports(m,setter)) return null;
  const state = {m,c,key,setter:sel(setter)};
  if(key==="pin" || key==="mute") {
    const open = !!yes(c,sel(getter));
    state.value = key==="mute" ? !open : open;
  } else if(key==="remark") {
    state.value = readString(invoke(c,sel(getter)));
  } else {
    const tags = service("ContactTagMgr");
    if(!supports(tags,"LabelNameToId:") || !supports(tags,"IdToLabelName:")) return null;
    const tag = call("uint32",P)(tags,sel("LabelNameToId:"),ns(label));
    if(!tag || readString(call(P,"uint32")(tags,sel("IdToLabelName:"),tag))!==label) return null;
    const ids = readString(invoke(c,sel(getter))).split(",").filter(Boolean);
    if(!ids.every(s=>/^\d+$/.test(s))) return null;
    state.value = ids.includes(String(tag));
    state.labels = state.value ? ids.filter(x=>x!==String(tag)) : [...ids,String(tag)];
  }
  return state;
}
rpc.exports = {
  capabilities() {
    return scoped(()=>{
      const m=service("CContactMgr");
      if (!supports(m,"getSelfContact") || !supports(m,"getContactByNameFromDB:")) return {};
      const me=invoke(m,sel("getSelfContact")), result={};
      for(const [k,[get,set]] of Object.entries(settings)) result[k]=!!(supports(me,get)&&supports(m,set));
      result["add-label"]=result["remove-label"]=result.label && !!supports(service("ContactTagMgr"),"LabelNameToId:");
      delete result.label;
      return result;
    });
  },
  matches(owner) { return scoped(()=>!manager(owner).isNull()); },
  read(owner,id,action,label) { return scoped(()=>contact(owner,id,action,label)?.value ?? null); },
  change(owner,id,action,label,before,target) {
    return scoped(()=>{
      const state=contact(owner,id,action,label);
      if(!state || state.value!==before || before===target) return false;
      const {m,c,key,setter,labels}=state;
      if(key==="mute" || key==="pin")
        return !!call("bool",P,"bool","bool")(m,setter,c,Number(key==="mute" ? !target : target),1);
      const value=key==="remark" ? target : labels.join(",");
      return !!call("bool",P,P)(m,setter,c,ns(value));
    });
  }
};
