-- Local handset presentation. Providers retain authority over their own actions.
local D=DerwenMobilePhone
D.CALL_TONES={'CLASSIC','DIGITAL','SOFT CHIME','SILENT'}
function D:getCallScope()
 local m=g_currentMission;local info=m and m.missionInfo or {};local dynamic=m and m.missionDynamicInfo or {}
 return tostring(info.savegameDirectory or info.savegameIndex or dynamic.serverName or '')..':'..tostring(info.mapId or dynamic.mapId or '')..':'..tostring(self:getLocalFarmId())
end
function D:callClock()
 local e=g_currentMission and g_currentMission.environment
 return e and ((e.currentMonotonicDay or e.currentDay or 0)+(e.dayTime or 0)/86400000) or 0
end
function D:callsReady()
 local m=g_currentMission
 return self.loaded and m and m:getIsClient() and g_localPlayer and self:getLocalFarmId()>0
  and not self.pendingCall and not (g_gui and g_gui.currentGui)
  and not m.paused and not (m.getIsPaused and m:getIsPaused())
end
local load=D.loadDisplaySettings
function D:loadDisplaySettings()
 load(self);self.callHistory={};self.callProviders={};self.ringtoneIndex=1;self.callVolume=100
 local path=self:getDisplaySettingsPath();if not path or not fileExists(path) then return end
 local x=XMLFile.load('phoneCalls',path);if not x then return end
 self.ringtoneIndex=math.max(1,math.min(4,x:getInt('derwenMobilePhoneSettings#ringtone',1)))
 self.callVolume=math.max(0,math.min(100,x:getInt('derwenMobilePhoneSettings#callVolume',100)))
 for i=0,49 do
  local k='derwenMobilePhoneSettings.call('..i..')';local token=x:getString(k..'#token')
  if token then
   local row={token=token,source=x:getString(k..'#source',''),advisor=x:getString(k..'#advisor',''),scope=x:getString(k..'#scope',''),status=x:getString(k..'#status','MISSED'),at=x:getFloat(k..'#at',0),nextAt=x:getFloat(k..'#nextAt',0)}
   if row.status=='RINGING' then row.status='MISSED' end
   if D.ADVISORS[row.advisor] and #row.token<=250 and #row.source<=100 and #row.scope<=600 and row.at==row.at and row.nextAt==row.nextAt then self.callHistory[#self.callHistory+1]=row end
  end
 end
 x:delete()
end
local save=D.saveDisplaySettings
function D:saveDisplaySettings()
 save(self);local path=self:getDisplaySettingsPath();if not path then return end
 local x=XMLFile.load('phoneCalls',path);if not x then return end
 x:setInt('derwenMobilePhoneSettings#ringtone',self.ringtoneIndex or 1);x:setInt('derwenMobilePhoneSettings#callVolume',self.callVolume or 100)
 for i,row in ipairs(self.callHistory or {}) do
  local k='derwenMobilePhoneSettings.call('..(i-1)..')'
  for _,key in ipairs({'token','source','advisor','scope','status'}) do x:setString(k..'#'..key,row[key]) end
  x:setFloat(k..'#at',row.at);x:setFloat(k..'#nextAt',row.nextAt or 0)
 end
 x:save();x:delete()
end
function D:stopIncomingSound()
 if self.callSample and g_soundManager then g_soundManager:stopSample(self.callSample) end
end
function D:playIncomingSound()
 self:stopIncomingSound();if (self.ringtoneIndex or 1)==4 or (self.callVolume or 100)==0 or not g_soundManager then return end
 if not self.callSamples then
  self.callSamples={};local x=loadXMLFile('phoneRingtones',self.modDirectory..'sounds.xml')
  if not x or x==0 then return end
  for i=1,3 do self.callSamples[i]=g_soundManager:loadSample2DFromXML(x,'sounds','ringtone'..i,self.modDirectory,1,AudioGroup.GUI) end
  delete(x)
 end
 self.callSample=self.callSamples[self.ringtoneIndex or 1]
 if self.callSample then
  if g_soundManager.setSampleVolumeScale then g_soundManager:setSampleVolumeScale(self.callSample,(self.callVolume or 100)/100) end
  g_soundManager:playSample(self.callSample)
 end
end
function D:registerCallProvider(id,provider)
 if type(id)~='string' or #id>100 or type(provider)~='table' or type(provider.onAnswer)~='function' or type(provider.isRelevant)~='function' then return false end
 self.callProviders=self.callProviders or {};self.callProviders[id]=provider;return true
end
function D:offerIncomingCall(source,advisor,token)
 if not self:callsReady() or self.incomingCall or self.isOpen or type(token)~='string' or #token>250 or not D.ADVISORS[advisor] then return false end
 local provider=self.callProviders and self.callProviders[source];if not provider then return false end
 local ok,relevant=pcall(provider.isRelevant,token);if not ok or not relevant then return false end
 local scope=self:getCallScope();local clock=self:callClock();self.callHistory=self.callHistory or {}
 local found
 for _,row in ipairs(self.callHistory) do
  if row.scope==scope and row.source==source and row.token==token then
   if row.status~='DEFERRED' or clock<(row.nextAt or 0) then return false end
   found=row
  end
  if row.scope==scope and clock-row.at<1-1e-8 then return false end
 end
 local row=found or {};row.source=source;row.token=token;row.advisor=advisor;row.scope=scope;row.at=clock;row.status='RINGING';row.nextAt=0
 if not found then table.insert(self.callHistory,1,row) end
 while #self.callHistory>50 do table.remove(self.callHistory) end
 self.incomingCall={row=row,remaining=15000,soundMs=0,mission=g_currentMission};self:saveDisplaySettings();return true
end
function D:finishIncoming(status)
 local c=self.incomingCall;if not c then return end
 c.row.status=status;self.incomingCall=nil;self:stopIncomingSound();self:saveDisplaySettings()
 if self.screenMode=='incoming' then self:showHome() end
 return c.row
end
function D:answerIncoming(row)
 row=row or self:finishIncoming('ANSWERED');if not row then return end
 if row.scope~=self:getCallScope() then return end
 local provider=self.callProviders and self.callProviders[row.source]
 local ok,relevant=false,false;if provider then ok,relevant=pcall(provider.isRelevant,row.token) end
 if not ok or not relevant then InfoDialog.show('This call is no longer current.');return end
 row.status='ANSWERED';self:saveDisplaySettings();self:setOpen(false)
 local mission=g_currentMission;local scope=row.scope
 local function finish(result)
  if self.loaded and mission==g_currentMission and scope==self:getCallScope() then
   row.status=result=='later' and 'DEFERRED' or 'ANSWERED';row.nextAt=result=='later' and self:callClock()+1 or 0;self:saveDisplaySettings()
  end
 end
 local opened,result=pcall(provider.onAnswer,row.token,finish)
 if not opened or result~=true then InfoDialog.show('This contact is currently unavailable.') end
end
function D:openRecentCalls()
 local rows,labels={},{}
 for _,row in ipairs(self.callHistory or {}) do if row.scope==self:getCallScope() then
  rows[#rows+1]=row;labels[#labels+1]=(D.ADVISORS[row.advisor] or {}).name..' | '..row.status..' | Day '..math.floor(row.at)
 end end
 if #rows==0 then InfoDialog.show('No recent calls.');return end
 local scope=self:getCallScope();self:setOpen(false)
 OptionDialog.show(function(i) if rows[i] and self.loaded and scope==self:getCallScope() then self:answerIncoming(rows[i]) end end,'Select a call to call back.','Recent calls',labels)
end
local api=D.installPublicAPI
function D:installPublicAPI()
 api(self);local a=self.publicAPI;if not a then return end
 a.incomingCalls=true
 a.registerCallProvider=function(id,p) return self:registerCallProvider(id,p) end
 a.offerIncomingCall=function(source,advisor,token) return self:offerIncomingCall(source,advisor,token) end
end
local update=D.update
function D:update(dt)
 update(self,dt);local c=self.incomingCall;if not c then return end
 if c.mission~=g_currentMission or c.row.scope~=self:getCallScope() then self:finishIncoming('MISSED');return end
 if not self:callsReady() then self:stopIncomingSound();return end
 c.remaining=c.remaining-math.max(0,dt or 0);c.soundMs=c.soundMs-math.max(0,dt or 0)
 if c.remaining<=0 then self:finishIncoming('MISSED');return end
 if c.soundMs<=0 then self:playIncomingSound();c.soundMs=3000 end
end
local open=D.setOpen
function D:setOpen(value) open(self,value);if value and self.incomingCall then self.screenMode='incoming' end end
local close=D.onClose
function D:onClose(a,v) if v~=0 and self.incomingCall and self.isOpen then self:finishIncoming('DECLINED');return end;return close(self,a,v) end
local call=D.onCallContact
function D:onCallContact(a,v) if v~=0 and self.isOpen and self.incomingCall then return self:answerIncoming() end;return call(self,a,v) end
local previous,nextAction=D.onPrevious,D.onNext
function D:changeCallSetting(direction)
 local setting=self.phoneSetting or 1
 if setting==1 then return self:changeTextSize(direction) end
 if setting==2 then self.ringtoneIndex=((self.ringtoneIndex or 1)-1+direction)%4+1;self:playIncomingSound()
 else self.callVolume=math.max(0,math.min(100,(self.callVolume or 100)+direction*10));self:playIncomingSound() end
 self:saveDisplaySettings()
end
function D:onPrevious(a,v)
 if v~=0 and self.isOpen and self.screenMode=='settings' then return self:changeCallSetting(-1) end
 if v~=0 and self.isOpen and self.screenMode=='home' then return self:openRecentCalls() end
 if self.screenMode~='incoming' then return previous(self,a,v) end
end
function D:onNext(a,v)
 if v~=0 and self.isOpen and self.screenMode=='settings' then return self:changeCallSetting(1) end
 if self.screenMode~='incoming' then return nextAction(self,a,v) end
end
for _,key in ipairs({'onScrollUp','onScrollDown'}) do
 local old=D[key];local delta=key=='onScrollUp' and -1 or 1
 D[key]=function(self,a,v)
  if v~=0 and self.isOpen and self.screenMode=='settings' then self.phoneSetting=((self.phoneSetting or 1)-1+delta)%3+1;return end
  return old(self,a,v)
 end
end
local buttons=D.getMouseButtonAt
function D:getMouseButtonAt(x,y)
 if self.screenMode=='incoming' then
  if self:isPointInRect(x,y,self:getPixelRect(110,610,196,700)) or self:isPointInRect(x,y,self:getPixelRect(214,574,300,660)) then return 'callContact' end
  if self:isPointInRect(x,y,self:getPixelRect(316,610,402,700)) then return 'close' end
  return nil
 elseif self.screenMode=='home' and self:isPointInRect(x,y,self:getPixelRect(104,554,188,616)) then return 'recentCalls'
 elseif self.screenMode=='settings' then
  if self:isPointInRect(x,y,self:getPixelRect(230,548,282,602)) then return 'scrollUp' end
  if self:isPointInRect(x,y,self:getPixelRect(230,626,282,680)) then return 'scrollDown' end
 end
 return buttons(self,x,y)
end
local mouse=D.onMouseEvent
function D:onMouseEvent(x,y,down,up,button)
 if self.isOpen and down and button==1 and self:getMouseButtonAt(x,y)=='recentCalls' then self:openRecentCalls();return true end
 return mouse(self,x,y,down,up,button)
end
local destroy=D.deleteMap
function D:deleteMap()
 if self.incomingCall then self:finishIncoming('MISSED') end
 self:stopIncomingSound();for _,sample in pairs(self.callSamples or {}) do if sample and g_soundManager then g_soundManager:deleteSample(sample) end end
 self.callSamples=nil;return destroy(self)
end
local draw=D.draw
function D:draw()
 draw(self)
 if self.incomingCall and not self.isOpen and self:callsReady() then
  setTextAlignment(RenderText.ALIGN_CENTER);setTextColor(1,1,1,1)
  renderText(.5,.88,.018,'Incoming call: '..D.ADVISORS[self.incomingCall.row.advisor].name..' | Open phone to answer')
  setTextAlignment(RenderText.ALIGN_LEFT)
 end
end

function D:getAdvisorForCall(id)
 local a=D.ADVISORS[id];return {name=a.name,role=a.role,portrait=self.modDirectory..'gui/advisors/'..a.portrait..'.dds'}
end

function D:getMissedCallsCount()
 local count=0;for _,row in ipairs(self.callHistory or {}) do if row.scope==self:getCallScope() and (row.status=='MISSED' or row.status=='DECLINED') then count=count+1 end end;return count
end

local deleteMessage=D.onDelete
function D:onDelete(a,v) if self.incomingCall then return end;return deleteMessage(self,a,v) end
local contacts=D.onContacts
function D:onContacts(a,v) if self.incomingCall then return end;return contacts(self,a,v) end
