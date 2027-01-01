package dev.pokyu.sosoremote;

import org.json.JSONArray;
import org.json.JSONObject;
import org.junit.Test;

import java.util.UUID;

import static org.junit.Assert.*;

public final class ComputerTest {
    final UUID account = UUID.randomUUID(), local = UUID.randomUUID(), mac = UUID.randomUUID();
    private JSONObject device(UUID id,String status) throws Exception {
        return new JSONObject().put("id",id.toString()).put("platform","mac").put("name","  Study  ")
                .put("canHost",true).put("relayStatus",status).put("onlineUntil","2030-01-01T00:00:36.000Z");
    }
    private JSONObject snapshot(JSONObject... members) throws Exception {
        JSONArray list = new JSONArray().put(device(local,"ready").put("platform","iPhone").put("deviceKind","android"));
        for (var member : members) list.put(member);
        return new JSONObject().put("accountID",account.toString()).put("devices",list)
                .put("serverTime","2030-01-01T00:00:15.000Z");
    }
    @Test public void directorySeparatesPhoneAssistanceFromReachableComputers() throws Exception {
        var data = snapshot(device(UUID.randomUUID(),"ready").put("platform","iPad"),
                device(UUID.randomUUID(),"busy"), device(mac,"ready"),
                device(UUID.randomUUID(),"ready").put("canHost",false));
        var items = Computer.list(data,local,1000);
        assertEquals(3,items.size());
        assertEquals("Study",items.get(0).name());
        assertEquals(mac,items.get(0).id());
        assertEquals(account,items.get(0).account());
        assertEquals(Computer.State.READY,items.get(0).state(21999));
        assertEquals(Computer.State.OFFLINE,items.get(0).state(22000));
        assertEquals(Computer.State.BUSY,items.get(1).state(1001));
        assertEquals(Computer.State.DISABLED,items.get(2).state(1001));
    }
    @Test public void noStaleOrLocalOnlyTargets() throws Exception {
        var data = snapshot(device(mac,"ready").put("network","lan"),device(UUID.randomUUID(),"off"),
                device(UUID.randomUUID(),"ready").put("onlineUntil","2029-12-31T23:59:54.000Z"));
        var items = Computer.list(data,local,1000);
        assertEquals(Computer.State.UNSUPPORTED,items.get(0).state(1000));
        assertEquals(Computer.State.PREPARING,items.get(1).state(1000));
        assertEquals(Computer.State.OFFLINE,items.get(2).state(1000));
        assertThrows(Exception.class,()->Computer.list(data,UUID.randomUUID(),1000));
        assertThrows(Exception.class,()->Computer.list(snapshot(device(mac,"ready"),device(mac,"ready")),local,1000));
    }
    @Test public void admissionMustMatchBothDevicesAndPublishedGeneration() throws Exception {
        var item = Computer.list(snapshot(device(mac,"ready")),local,0).get(0);
        UUID generation = UUID.randomUUID();
        var host = new JSONObject().put("id",mac.toString()).put("generation",generation.toString())
                .put("responds",true).put("hostname",mac+".relay.invalid");
        assertEquals(generation,item.checkHost(host));
        var grant = new JSONObject().put("hostID",mac.toString()).put("generation",generation.toString())
                .put("controllerID",local.toString()).put("relayID",UUID.randomUUID().toString());
        assertEquals(grant.getString("relayID"),item.checkGrant(grant,local,generation).toString());
        assertThrows(Exception.class,()->item.checkGrant(grant,mac,generation));
        assertThrows(Exception.class,()->item.checkGrant(grant,local,UUID.randomUUID()));
        assertThrows(Exception.class,()->item.checkGrant(grant.put("hostID",local.toString()),local,generation));
        assertThrows(Exception.class,()->item.checkHost(host.put("hostname","other.local")));
    }
}
